using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

namespace LogiSwitch
{
    internal sealed class FollowKeyboardConfig
    {
        public bool enabled;
        public Dictionary<string, int> target;
        public int confirm_ms;

        public FollowKeyboardConfig()
        {
            enabled = true;
            target = new Dictionary<string, int>();
            target["mouse"] = 2;
            confirm_ms = 250;
        }
    }

    internal sealed class SwitchConfig
    {
        public Dictionary<string, Dictionary<string, int>> hotkeys;
        public FollowKeyboardConfig follow_keyboard;
        public int cooldown_ms;

        public SwitchConfig()
        {
            hotkeys = new Dictionary<string, Dictionary<string, int>>();
            follow_keyboard = new FollowKeyboardConfig();
            cooldown_ms = 900;
        }

        public static SwitchConfig DefaultWin()
        {
            SwitchConfig cfg = new SwitchConfig();
            Dictionary<string, int> target = new Dictionary<string, int>();
            target["mouse"] = 2;
            target["keyboard"] = 2;
            cfg.hotkeys["ctrl+alt+grave"] = target;
            cfg.hotkeys["ctrl+alt+2"] = new Dictionary<string, int>(target);
            cfg.follow_keyboard.enabled = true;
            cfg.follow_keyboard.target = new Dictionary<string, int>();
            cfg.follow_keyboard.target["mouse"] = 2;
            cfg.follow_keyboard.confirm_ms = 250;
            cfg.cooldown_ms = 900;
            return cfg;
        }

        public static string ConfigPath
        {
            get { return Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "config.json"); }
        }

        public static SwitchConfig LoadOrCreate()
        {
            string path = ConfigPath;
            try
            {
                if (File.Exists(path))
                {
                    string json = File.ReadAllText(path, Encoding.UTF8);
                    JavaScriptSerializer ser = new JavaScriptSerializer();
                    SwitchConfig loaded = ser.Deserialize<SwitchConfig>(json);
                    if (loaded != null)
                    {
                        if (loaded.hotkeys == null) loaded.hotkeys = new Dictionary<string, Dictionary<string, int>>();
                        if (loaded.follow_keyboard == null) loaded.follow_keyboard = new FollowKeyboardConfig();
                        if (loaded.follow_keyboard.target == null)
                        {
                            loaded.follow_keyboard.target = new Dictionary<string, int>();
                            loaded.follow_keyboard.target["mouse"] = 2;
                        }
                        if (loaded.cooldown_ms < 100) loaded.cooldown_ms = 900;
                        return loaded;
                    }
                }
            }
            catch
            {
            }
            SwitchConfig def = DefaultWin();
            def.Save();
            return def;
        }

        public void Save()
        {
            try
            {
                JavaScriptSerializer ser = new JavaScriptSerializer();
                string raw = ser.Serialize(this);
                File.WriteAllText(ConfigPath, PrettyJson(raw), new UTF8Encoding(false));
            }
            catch
            {
            }
        }

        private static string PrettyJson(string json)
        {
            StringBuilder sb = new StringBuilder();
            int indent = 0;
            bool inString = false;
            bool escaped = false;
            for (int i = 0; i < json.Length; i++)
            {
                char ch = json[i];
                if (escaped) { sb.Append(ch); escaped = false; continue; }
                if (ch == '\\' && inString) { sb.Append(ch); escaped = true; continue; }
                if (ch == '"') { inString = !inString; sb.Append(ch); continue; }
                if (inString) { sb.Append(ch); continue; }
                if (ch == '{' || ch == '[')
                {
                    sb.Append(ch);
                    sb.AppendLine();
                    indent++;
                    sb.Append(new string(' ', indent * 2));
                }
                else if (ch == '}' || ch == ']')
                {
                    sb.AppendLine();
                    indent = Math.Max(0, indent - 1);
                    sb.Append(new string(' ', indent * 2));
                    sb.Append(ch);
                }
                else if (ch == ',')
                {
                    sb.Append(ch);
                    sb.AppendLine();
                    sb.Append(new string(' ', indent * 2));
                }
                else if (ch == ':')
                {
                    sb.Append(": ");
                }
                else if (!char.IsWhiteSpace(ch))
                {
                    sb.Append(ch);
                }
            }
            sb.AppendLine();
            return sb.ToString();
        }
    }

    internal static class StartupHelper
    {
        private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string ValueName = "LogiSwitch";

        public static bool IsEnabled()
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(RunKeyPath, false))
                {
                    if (key == null) return false;
                    object val = key.GetValue(ValueName);
                    return val != null && !string.IsNullOrEmpty(val.ToString());
                }
            }
            catch { return false; }
        }

        public static void SetEnabled(bool enabled)
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(RunKeyPath, true))
                {
                    if (key == null) return;
                    if (enabled) key.SetValue(ValueName, "\"" + Application.ExecutablePath + "\"");
                    else if (key.GetValue(ValueName) != null) key.DeleteValue(ValueName, false);
                }
            }
            catch { }
        }
    }
}
