using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace LogiSwitch
{
    internal sealed class HotkeyWindow : NativeWindow, IDisposable
    {
        private readonly Dictionary<int, KeyValuePair<string, Dictionary<string, int>>> _bindings =
            new Dictionary<int, KeyValuePair<string, Dictionary<string, int>>>();
        private readonly Action<string, Dictionary<string, int>> _onHotkey;
        private readonly Action _onDeviceChange;
        private static readonly Dictionary<string, uint> VkMap = BuildVkMap();

        public HotkeyWindow(Action<string, Dictionary<string, int>> onHotkey, Action onDeviceChange)
        {
            _onHotkey = onHotkey;
            _onDeviceChange = onDeviceChange;
            CreateHandle(new CreateParams());
        }

        private static Dictionary<string, uint> BuildVkMap()
        {
            Dictionary<string, uint> m = new Dictionary<string, uint>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i <= 9; i++) m[((char)('0' + i)).ToString()] = (uint)(0x30 + i);
            for (int i = 0; i < 26; i++) m[((char)('a' + i)).ToString()] = (uint)(0x41 + i);
            for (int i = 1; i <= 20; i++) m["f" + i] = (uint)(0x6F + i);
            m["grave"] = 0xC0; m["`"] = 0xC0; m["~"] = 0xC0; m["tilde"] = 0xC0;
            m["tab"] = 0x09; m["enter"] = 0x0D; m["return"] = 0x0D;
            m["esc"] = 0x1B; m["escape"] = 0x1B; m["space"] = 0x20; m["backspace"] = 0x08;
            m["left"] = 0x25; m["up"] = 0x26; m["right"] = 0x27; m["down"] = 0x28;
            m["minus"] = 0xBD; m["-"] = 0xBD; m["equal"] = 0xBB; m["="] = 0xBB;
            m["lbracket"] = 0xDB; m["["] = 0xDB; m["rbracket"] = 0xDD; m["]"] = 0xDD;
            m["backslash"] = 0xDC; m["\\"] = 0xDC; m["semicolon"] = 0xBA; m[";"] = 0xBA;
            m["quote"] = 0xDE; m["'"] = 0xDE; m["comma"] = 0xBC; m[","] = 0xBC;
            m["period"] = 0xBE; m["."] = 0xBE; m["slash"] = 0xBF; m["/"] = 0xBF;
            return m;
        }

        public List<string> RegisterAll(Dictionary<string, Dictionary<string, int>> hotkeys)
        {
            UnregisterAll();
            List<string> failed = new List<string>();
            int id = 1;
            foreach (KeyValuePair<string, Dictionary<string, int>> kv in hotkeys)
            {
                uint mods, vk;
                if (!ParseHotkey(kv.Key, out mods, out vk))
                {
                    failed.Add(kv.Key + " (invalid)");
                    continue;
                }
                if (Native.RegisterHotKey(Handle, id, mods | Native.MOD_NOREPEAT, vk))
                {
                    _bindings[id] = kv;
                    id++;
                }
                else
                {
                    failed.Add(kv.Key + " (in use)");
                }
            }
            return failed;
        }

        public void UnregisterAll()
        {
            foreach (int id in _bindings.Keys) Native.UnregisterHotKey(Handle, id);
            _bindings.Clear();
        }

        private static bool ParseHotkey(string expr, out uint mods, out uint vk)
        {
            mods = 0;
            vk = 0;
            if (string.IsNullOrEmpty(expr)) return false;
            string[] parts = expr.Split('+');
            for (int i = 0; i < parts.Length; i++)
            {
                string tok = parts[i].Trim().ToLowerInvariant();
                if (tok.Length == 0) continue;
                if (tok == "ctrl" || tok == "control") mods |= Native.MOD_CONTROL;
                else if (tok == "alt" || tok == "option" || tok == "opt") mods |= Native.MOD_ALT;
                else if (tok == "shift") mods |= Native.MOD_SHIFT;
                else if (tok == "win" || tok == "cmd" || tok == "command" || tok == "super" || tok == "meta") mods |= Native.MOD_WIN;
                else
                {
                    uint code;
                    if (!VkMap.TryGetValue(tok, out code)) return false;
                    vk = code;
                }
            }
            return vk != 0;
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == Native.WM_HOTKEY)
            {
                int id = m.WParam.ToInt32();
                KeyValuePair<string, Dictionary<string, int>> binding;
                if (_bindings.TryGetValue(id, out binding))
                {
                    _onHotkey(binding.Key, binding.Value);
                }
            }
            else if (m.Msg == Native.WM_DEVICECHANGE)
            {
                if (m.WParam.ToInt32() == Native.DBT_DEVNODES_CHANGED && _onDeviceChange != null)
                {
                    _onDeviceChange();
                }
            }
            base.WndProc(ref m);
        }

        public void Dispose()
        {
            UnregisterAll();
            if (Handle != IntPtr.Zero) DestroyHandle();
        }
    }

    internal sealed class TrayAppContext : ApplicationContext
    {
        private readonly NotifyIcon _tray;
        private readonly ContextMenuStrip _menu;
        private readonly HotkeyWindow _hotkeyWin;
        private readonly Stopwatch _clock = Stopwatch.StartNew();
        private readonly object _stateLock = new object();

        private SwitchConfig _config;
        private ReceiverInterruptWatcher _irqWatcher;
        private readonly Dictionary<string, LogitechDevice> _deviceCache = new Dictionary<string, LogitechDevice>();
        private readonly Dictionary<string, bool> _slotOnline = new Dictionary<string, bool>();

        private long _lastSwitchMs = -1000000;
        private int _hotplugGeneration;
        private volatile bool _isSleeping;
        private volatile string _statusLine = "Ready (IRQ-driven)";
        private Icon _trayIcon;

        public TrayAppContext()
        {
            AppLog.Write("=== LogiSwitch Windows started (0x41 IRQ-driven, zero timers) ===");
            _config = SwitchConfig.LoadOrCreate();

            _menu = new ContextMenuStrip();
            _menu.Opening += OnMenuOpening;

            _trayIcon = CreateTrayIcon();
            _tray = new NotifyIcon();
            _tray.Icon = _trayIcon;
            _tray.Text = "LogiSwitch — Hardware IRQ Logitech Switcher";
            _tray.ContextMenuStrip = _menu;
            _tray.Visible = true;
            _tray.DoubleClick += delegate { OnSwitchNow(); };

            SystemEvents.PowerModeChanged += OnPowerModeChanged;

            _hotkeyWin = new HotkeyWindow(OnHotkeyTriggered, OnUsbTopologyChanged);
            RegisterConfiguredHotkeys();

            RestartWatchersAndCacheAsync("startup");
        }

        private void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
        {
            if (e.Mode == PowerModes.Suspend)
            {
                _isSleeping = true;
                AppLog.Write("System suspending -> pause follow triggers");
            }
            else if (e.Mode == PowerModes.Resume)
            {
                AppLog.Write("System resumed -> rebuilding IRQ watcher in 3s");
                ThreadPool.QueueUserWorkItem(delegate
                {
                    Thread.Sleep(3000);
                    _isSleeping = false;
                    RestartWatchersAndCacheAsync("resume");
                });
            }
        }

        private void OnUsbTopologyChanged()
        {
            int gen = Interlocked.Increment(ref _hotplugGeneration);
            ThreadPool.QueueUserWorkItem(delegate
            {
                Thread.Sleep(800);
                if (gen != _hotplugGeneration) return;
                RestartWatchersAndCacheAsync("usb-hotplug");
            });
        }

        private void RestartWatchersAndCacheAsync(string reason)
        {
            ThreadPool.QueueUserWorkItem(delegate
            {
                AppLog.Write("Rebuilding device cache & IRQ pipes (" + reason + ")...");
                List<string> warnings;
                List<LogitechDevice> devs = HidPPEngine.DiscoverDevices(out warnings);

                lock (_stateLock)
                {
                    foreach (LogitechDevice d in devs)
                    {
                        _deviceCache[d.SlotKey] = d;
                        _slotOnline[d.SlotKey] = true;
                    }
                    if (_irqWatcher != null)
                    {
                        _irqWatcher.Dispose();
                        _irqWatcher = null;
                    }
                    _irqWatcher = new ReceiverInterruptWatcher(OnReceiverConnectionInterrupt);
                    _irqWatcher.Start();
                }

                if (devs.Count > 0)
                {
                    _statusLine = string.Format("IRQ Ready ({0} cached)", devs.Count);
                }
                else
                {
                    _statusLine = "IRQ Ready (waiting for devices)";
                }
            });
        }

        private void OnReceiverConnectionInterrupt(HidInterfaceInfo irqIface, byte devIdx, bool linkLost, string rawHex)
        {
            string slotKey = string.Format("{0}|dev=0x{1:X2}", irqIface.ReceiverGroupKey, devIdx);
            LogitechDevice cachedDev;
            bool prevOnline = false;

            lock (_stateLock)
            {
                _deviceCache.TryGetValue(slotKey, out cachedDev);
                _slotOnline.TryGetValue(slotKey, out prevOnline);
                _slotOnline[slotKey] = !linkLost;
            }

            AppLog.Write(string.Format("IRQ 0x41: PID=0x{0:X4} dev=0x{1:X2} ({2}) linkLost={3} prevOnline={4} raw=[{5}]",
                irqIface.ProductId, devIdx, cachedDev != null ? cachedDev.Name : "unknown", linkLost, prevOnline, rawHex));

            if (!linkLost)
            {
                if (cachedDev == null)
                {
                    ThreadPool.QueueUserWorkItem(delegate
                    {
                        Thread.Sleep(60);
                        List<HidInterfaceInfo> all = HidPPEngine.EnumerateInterfaces();
                        HidInterfaceInfo preferred = irqIface;
                        foreach (HidInterfaceInfo cand in all)
                        {
                            if (cand.IsReceiver && cand.ReceiverGroupKey == irqIface.ReceiverGroupKey && cand.OutputReportLen == 20)
                            {
                                preferred = cand;
                                break;
                            }
                        }
                        LogitechDevice probed = HidPPEngine.ProbeSingleSlot(preferred, devIdx);
                        if (probed != null)
                        {
                            int count;
                            lock (_stateLock)
                            {
                                _deviceCache[probed.SlotKey] = probed;
                                _slotOnline[probed.SlotKey] = true;
                                count = _deviceCache.Count;
                            }
                            AppLog.Write(string.Format("Auto-warmed on arrival: {0} ({1}) dev=0x{2:X2} ChangeHost=0x{3:X2}",
                                probed.Name, probed.Kind, devIdx, probed.ChangeHostFeatureIdx));
                            _statusLine = string.Format("IRQ Ready ({0} cached)", count);
                        }
                    });
                }
                return;
            }

            if (!_config.follow_keyboard.enabled || _isSleeping) return;
            if (cachedDev == null || cachedDev.Kind != "keyboard") return;

            long now = _clock.ElapsedMilliseconds;
            if ((now - _lastSwitchMs) < Math.Max(_config.cooldown_ms, 1000)) return;
            _lastSwitchMs = now;

            AppLog.Write(string.Format("IRQ follow triggered: {0} left host -> switching mouse", cachedDev.Name));
            HashSet<string> mouseOnly = new HashSet<string>();
            mouseOnly.Add("mouse");
            PerformFastSwitchAsync(_config.follow_keyboard.target, mouseOnly, "0x41 IRQ");
        }

        private void RegisterConfiguredHotkeys()
        {
            List<string> failed = _hotkeyWin.RegisterAll(_config.hotkeys);
            if (failed.Count > 0)
            {
                _statusLine = "Hotkey bind failed: " + string.Join(", ", failed.ToArray());
            }
        }

        private static Icon CreateTrayIcon()
        {
            try
            {
                Icon exeIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
                if (exeIcon != null) return exeIcon;
            }
            catch
            {
            }

            using (Bitmap bmp = new Bitmap(32, 32))
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.Transparent);
                using (GraphicsPath bgPath = CreateRoundedRect(new Rectangle(1, 1, 30, 30), 7))
                using (LinearGradientBrush bg = new LinearGradientBrush(
                    new Point(1, 1), new Point(31, 31),
                    Color.FromArgb(255, 28, 43, 76),
                    Color.FromArgb(255, 10, 16, 32)))
                {
                    g.FillPath(bg, bgPath);
                    using (Pen rim = new Pen(Color.FromArgb(45, 255, 255, 255), 1.0f))
                    {
                        g.DrawPath(rim, bgPath);
                    }
                }
                using (Pen topPen = new Pen(Color.FromArgb(255, 56, 189, 248), 2.3f))
                {
                    topPen.StartCap = LineCap.Round;
                    topPen.EndCap = LineCap.Round;
                    topPen.LineJoin = LineJoin.Round;
                    g.DrawLine(topPen, 7, 11, 24, 11);
                    g.DrawLine(topPen, 20, 7, 24, 11);
                    g.DrawLine(topPen, 20, 15, 24, 11);
                }
                using (Pen botPen = new Pen(Color.FromArgb(255, 45, 212, 191), 2.3f))
                {
                    botPen.StartCap = LineCap.Round;
                    botPen.EndCap = LineCap.Round;
                    botPen.LineJoin = LineJoin.Round;
                    g.DrawLine(botPen, 25, 19, 8, 19);
                    g.DrawLine(botPen, 12, 15, 8, 19);
                    g.DrawLine(botPen, 12, 23, 8, 19);
                }
                using (SolidBrush dimDot = new SolidBrush(Color.FromArgb(80, 255, 255, 255)))
                using (SolidBrush litDot = new SolidBrush(Color.FromArgb(245, 240, 250, 255)))
                {
                    g.FillEllipse(dimDot, 10, 25, 2.5f, 2.5f);
                    g.FillEllipse(litDot, 14.8f, 25, 2.6f, 2.6f);
                    g.FillEllipse(dimDot, 19.6f, 25, 2.5f, 2.5f);
                }
                IntPtr hIcon = bmp.GetHicon();
                Icon icon = (Icon)Icon.FromHandle(hIcon).Clone();
                Native.DestroyIcon(hIcon);
                return icon;
            }
        }

        private static GraphicsPath CreateRoundedRect(Rectangle bounds, int radius)
        {
            int d = radius * 2;
            GraphicsPath path = new GraphicsPath();
            path.AddArc(bounds.X, bounds.Y, d, d, 180, 90);
            path.AddArc(bounds.Right - d, bounds.Y, d, d, 270, 90);
            path.AddArc(bounds.Right - d, bounds.Bottom - d, d, d, 0, 90);
            path.AddArc(bounds.X, bounds.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        private void OnHotkeyTriggered(string expr, Dictionary<string, int> targets)
        {
            long now = _clock.ElapsedMilliseconds;
            if ((now - _lastSwitchMs) < _config.cooldown_ms) return;
            _lastSwitchMs = now;
            PerformFastSwitchAsync(targets, null, "hotkey " + expr);
        }

        private void PerformFastSwitchAsync(Dictionary<string, int> targets, HashSet<string> allowedKinds, string reason)
        {
            _statusLine = "Switching (" + reason + ")...";
            ThreadPool.QueueUserWorkItem(delegate
            {
                List<LogitechDevice> snapshot = new List<LogitechDevice>();
                lock (_stateLock)
                {
                    foreach (LogitechDevice d in _deviceCache.Values) snapshot.Add(d);
                }

                bool hasMatch = false;
                foreach (LogitechDevice d in snapshot)
                {
                    if (allowedKinds == null || allowedKinds.Count == 0 || allowedKinds.Contains(d.Kind))
                    {
                        hasMatch = true;
                        break;
                    }
                }
                if (!hasMatch)
                {
                    List<string> dw;
                    snapshot = HidPPEngine.DiscoverDevices(out dw);
                    lock (_stateLock)
                    {
                        foreach (LogitechDevice d in snapshot)
                        {
                            _deviceCache[d.SlotKey] = d;
                            _slotOnline[d.SlotKey] = true;
                        }
                    }
                }

                List<string> warnings;
                List<string> switched = HidPPEngine.FastSwitchCached(snapshot, targets, allowedKinds, out warnings);
                if (switched.Count > 0) _statusLine = "Switched: " + string.Join(" | ", switched.ToArray());
                else if (warnings.Count > 0) _statusLine = "Warn: " + warnings[0];
                else _statusLine = "No matching online device";
            });
        }

        private void OnMenuOpening(object sender, System.ComponentModel.CancelEventArgs e)
        {
            _menu.Items.Clear();

            ToolStripMenuItem title = new ToolStripMenuItem("LogiSwitch (IRQ-Driven)");
            title.Enabled = false;
            _menu.Items.Add(title);

            ToolStripMenuItem st = new ToolStripMenuItem("Status: " + _statusLine);
            st.Enabled = false;
            _menu.Items.Add(st);

            _menu.Items.Add(new ToolStripSeparator());

            List<LogitechDevice> devs = new List<LogitechDevice>();
            lock (_stateLock)
            {
                foreach (LogitechDevice d in _deviceCache.Values) devs.Add(d);
            }
            if (devs.Count == 0)
            {
                ToolStripMenuItem empty = new ToolStripMenuItem("Devices: (waiting or click Refresh)");
                empty.Enabled = false;
                _menu.Items.Add(empty);
            }
            else
            {
                foreach (LogitechDevice dev in devs)
                {
                    bool isOnline = false;
                    lock (_stateLock) { _slotOnline.TryGetValue(dev.SlotKey, out isOnline); }
                    string label = string.Format("• {0} ({1} · {2})",
                        dev.Name, dev.Interface.Transport, isOnline ? "Online" : "Away");
                    ToolStripMenuItem dItem = new ToolStripMenuItem(label);
                    dItem.Enabled = false;
                    _menu.Items.Add(dItem);
                }
            }

            _menu.Items.Add(new ToolStripSeparator());

            string hkLabel = "ctrl+alt+grave";
            foreach (string k in _config.hotkeys.Keys) { hkLabel = k; break; }
            ToolStripMenuItem swNow = new ToolStripMenuItem(string.Format("Switch Now ({0})", hkLabel));
            swNow.Click += delegate { OnSwitchNow(); };
            _menu.Items.Add(swNow);

            ToolStripMenuItem refresh = new ToolStripMenuItem("Refresh Device Cache");
            refresh.Click += delegate { RestartWatchersAndCacheAsync("manual-refresh"); };
            _menu.Items.Add(refresh);

            _menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem fkItem = new ToolStripMenuItem("Follow Keyboard Easy-Switch");
            fkItem.Checked = _config.follow_keyboard.enabled;
            fkItem.Click += delegate
            {
                _config.follow_keyboard.enabled = !_config.follow_keyboard.enabled;
                _config.Save();
            };
            _menu.Items.Add(fkItem);

            ToolStripMenuItem bootItem = new ToolStripMenuItem("Launch at Startup");
            bootItem.Checked = StartupHelper.IsEnabled();
            bootItem.Click += delegate { StartupHelper.SetEnabled(!StartupHelper.IsEnabled()); };
            _menu.Items.Add(bootItem);

            _menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem editCfg = new ToolStripMenuItem("Edit config.json");
            editCfg.Click += delegate
            {
                if (!File.Exists(SwitchConfig.ConfigPath)) _config.Save();
                Process.Start("notepad.exe", "\"" + SwitchConfig.ConfigPath + "\"");
            };
            _menu.Items.Add(editCfg);

            ToolStripMenuItem reloadCfg = new ToolStripMenuItem("Reload config.json");
            reloadCfg.Click += delegate
            {
                _config = SwitchConfig.LoadOrCreate();
                RegisterConfiguredHotkeys();
                _statusLine = "Reloaded config.json";
            };
            _menu.Items.Add(reloadCfg);

            ToolStripMenuItem viewLog = new ToolStripMenuItem("Open LogiSwitch.log");
            viewLog.Click += delegate
            {
                AppLog.Write("Opened log file");
                Process.Start("notepad.exe", "\"" + AppLog.LogPath + "\"");
            };
            _menu.Items.Add(viewLog);

            _menu.Items.Add(new ToolStripSeparator());

            ToolStripMenuItem quit = new ToolStripMenuItem("Quit LogiSwitch");
            quit.Click += delegate { ExitThread(); };
            _menu.Items.Add(quit);
        }

        private void OnSwitchNow()
        {
            Dictionary<string, int> targets = null;
            foreach (Dictionary<string, int> v in _config.hotkeys.Values) { targets = v; break; }
            if (targets == null)
            {
                targets = new Dictionary<string, int>();
                targets["mouse"] = 2;
                targets["keyboard"] = 2;
            }
            _lastSwitchMs = _clock.ElapsedMilliseconds;
            PerformFastSwitchAsync(targets, null, "tray-click");
        }

        protected override void ExitThreadCore()
        {
            SystemEvents.PowerModeChanged -= OnPowerModeChanged;
            lock (_stateLock)
            {
                if (_irqWatcher != null)
                {
                    _irqWatcher.Dispose();
                    _irqWatcher = null;
                }
            }
            _hotkeyWin.Dispose();
            _tray.Visible = false;
            _tray.Dispose();
            if (_trayIcon != null) _trayIcon.Dispose();
            base.ExitThreadCore();
        }
    }
}
