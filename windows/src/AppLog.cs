using System;
using System.IO;
using System.Text;

namespace LogiSwitch
{
    internal static class AppLog
    {
        private static readonly object LockObj = new object();

        public static string LogPath
        {
            get { return Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "LogiSwitch.log"); }
        }

        public static void Write(string msg)
        {
            try
            {
                lock (LockObj)
                {
                    string line = string.Format("[{0}] {1}{2}",
                        DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff"),
                        msg,
                        Environment.NewLine);
                    File.AppendAllText(LogPath, line, new UTF8Encoding(false));
                }
            }
            catch
            {
            }
        }
    }
}
