using System;
using System.Collections.Generic;
using System.Threading;

namespace LogiSwitch
{
    /// <summary>
    /// Zero-polling hardware interrupt listener for Logitech Unifying & Logi Bolt USB receivers.
    /// Blocks in OS kernel WaitForMultipleObjects on OVERLAPPED ReadFile (0.00% CPU, 0 RF pings).
    /// </summary>
    internal sealed class ReceiverInterruptWatcher : IDisposable
    {
        private readonly ManualResetEvent _stopEvent = new ManualResetEvent(false);
        private readonly List<Thread> _threads = new List<Thread>();
        private readonly Action<HidInterfaceInfo, byte, bool, string> _onConnectionEvent;
        private bool _disposed;

        public ReceiverInterruptWatcher(Action<HidInterfaceInfo, byte, bool, string> onConnectionEvent)
        {
            _onConnectionEvent = onConnectionEvent;
        }

        public void Start()
        {
            List<HidInterfaceInfo> ifaces = HidPPEngine.EnumerateInterfaces();
            int startedCount = 0;

            foreach (HidInterfaceInfo info in ifaces)
            {
                if (!info.IsReceiver) continue;
                HidInterfaceInfo captured = info;
                Thread t = new Thread(delegate() { ListenLoop(captured); });
                t.IsBackground = true;
                t.Name = string.Format("LogiIRQ_{0:X4}_{1}B", info.ProductId, info.OutputReportLen);
                _threads.Add(t);
                t.Start();
                startedCount++;
            }
            AppLog.Write(string.Format("USB receiver IRQ watcher started ({0} interrupt pipes, zero timers)", startedCount));
        }

        private void ListenLoop(HidInterfaceInfo info)
        {
            WinHidChannel ch = null;
            try
            {
                ch = new WinHidChannel(info, true);
                if (info.OutputReportLen == 7)
                {
                    HidPPEngine.EnableReceiverWirelessNotifications(ch);
                }

                while (!_stopEvent.WaitOne(0))
                {
                    bool stopped;
                    byte[] pkt = ch.ReadReportBlocking(_stopEvent, out stopped);
                    if (stopped || pkt == null) break;

                    // HID++ 1.0/Bolt Device Connection notification: sub_id == 0x41
                    // Byte 0: 0x10 or 0x11 | Byte 1: devIdx (1..6) | Byte 2: 0x41 | Byte 4 bit 6 (0x40): 1=disconnected, 0=connected
                    if (pkt.Length >= 5 && (pkt[0] == HidPPEngine.REPORT_SHORT || pkt[0] == HidPPEngine.REPORT_LONG) && pkt[2] == 0x41)
                    {
                        byte devIdx = pkt[1];
                        if (devIdx < 1 || devIdx > 6) continue;
                        bool linkLost = (pkt[4] & 0x40) != 0;
                        string hex = BitConverter.ToString(pkt, 0, Math.Min(pkt.Length, 7));
                        _onConnectionEvent(info, devIdx, linkLost, hex);
                    }
                }
            }
            catch (Exception ex)
            {
                AppLog.Write(string.Format("Receiver IRQ listener exited (PID=0x{0:X4}, {1}B): {2}",
                    info.ProductId, info.OutputReportLen, ex.Message));
            }
            finally
            {
                if (ch != null) ch.Dispose();
            }
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _stopEvent.Set();
            foreach (Thread t in _threads)
            {
                try { t.Join(500); } catch { }
            }
            _threads.Clear();
            _stopEvent.Dispose();
        }
    }
}
