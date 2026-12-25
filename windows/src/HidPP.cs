using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace LogiSwitch
{
    internal sealed class HidInterfaceInfo
    {
        public string Path;
        public ushort VendorId;
        public ushort ProductId;
        public string ProductName;
        public string SerialNumber;
        public string Transport;
        public ushort UsagePage;
        public ushort Usage;
        public int InputReportLen;
        public int OutputReportLen;
        public bool IsReceiver;

        /// <summary>Groups sibling collections (7B 0x10 and 20B 0x11) belonging to the same physical receiver.</summary>
        public string ReceiverGroupKey
        {
            get
            {
                if (!string.IsNullOrEmpty(SerialNumber))
                {
                    return string.Format("{0:X4}:{1:X4}:{2}", VendorId, ProductId, SerialNumber);
                }
                string p = (Path ?? "").ToLowerInvariant();
                int idx = p.IndexOf("&col", StringComparison.Ordinal);
                if (idx > 0) return p.Substring(0, idx);
                return string.Format("{0:X4}:{1:X4}", VendorId, ProductId);
            }
        }

        public string InterfaceKind
        {
            get
            {
                string lower = (ProductName ?? "").ToLowerInvariant();
                if (lower.Contains("keyboard") || lower.Contains("keys") || lower.Contains("k380") ||
                    lower.Contains("k780") || lower.Contains("k860") || lower.Contains("mechanical"))
                {
                    return "keyboard";
                }
                if (lower.Contains("mouse") || lower.Contains("anywhere") || lower.Contains("master") ||
                    lower.Contains("lift") || lower.Contains("pebble") || lower.Contains("m720") ||
                    lower.Contains("vertical"))
                {
                    return "mouse";
                }
                if ((ProductId & 0xFF00) == 0xB300) return "keyboard";
                if ((ProductId & 0xFF00) == 0xB000) return "mouse";
                return "device";
            }
        }
    }

    internal sealed class LogitechDevice
    {
        public HidInterfaceInfo Interface;
        public byte DeviceIndex;
        public string Name;
        public int ProtoMajor;
        public int ProtoMinor;
        public byte ChangeHostFeatureIdx;
        public int NumHosts;
        public int CurrentHost; // 0-based
        public byte ReportId;

        public int CurrentChannel
        {
            get { return CurrentHost + 1; }
        }

        public string SlotKey
        {
            get { return string.Format("{0}|dev=0x{1:X2}", Interface.ReceiverGroupKey, DeviceIndex); }
        }

        public string Kind
        {
            get
            {
                string lower = (Name ?? "").ToLowerInvariant();
                if (lower.Contains("keyboard") || lower.Contains("keys") || lower.Contains("k380") ||
                    lower.Contains("k780") || lower.Contains("k860") || lower.Contains("mechanical"))
                {
                    return "keyboard";
                }
                if (lower.Contains("mouse") || lower.Contains("anywhere") || lower.Contains("master") ||
                    lower.Contains("lift") || lower.Contains("pebble") || lower.Contains("m720") ||
                    lower.Contains("vertical"))
                {
                    return "mouse";
                }
                return Interface.InterfaceKind;
            }
        }
    }

    internal sealed class WinHidChannel : IDisposable
    {
        public readonly HidInterfaceInfo Info;
        private IntPtr _handle;
        private ManualResetEvent _readEvent;
        private ManualResetEvent _writeEvent;
        private bool _disposed;

        public WinHidChannel(HidInterfaceInfo info, bool readWrite)
        {
            Info = info;
            uint access = readWrite ? (Native.GENERIC_READ | Native.GENERIC_WRITE) : Native.GENERIC_WRITE;
            _handle = Native.CreateFile(
                info.Path,
                access,
                Native.FILE_SHARE_READ | Native.FILE_SHARE_WRITE,
                IntPtr.Zero,
                Native.OPEN_EXISTING,
                Native.FILE_FLAG_OVERLAPPED,
                IntPtr.Zero
            );
            if (_handle == IntPtr.Zero || _handle == Native.INVALID_HANDLE_VALUE)
            {
                int err = Marshal.GetLastWin32Error();
                _handle = IntPtr.Zero;
                throw new IOException(string.Format("Failed to open HID device (WinError {0}): {1}", err, info.ProductName));
            }
            _readEvent = new ManualResetEvent(false);
            _writeEvent = new ManualResetEvent(false);
        }

        public void WriteReport(byte[] data)
        {
            if (_disposed || _handle == IntPtr.Zero) throw new ObjectDisposedException("WinHidChannel");
            int targetLen = Info.OutputReportLen > 0 ? Info.OutputReportLen : data.Length;
            byte[] payload = new byte[targetLen];
            Buffer.BlockCopy(data, 0, payload, 0, Math.Min(data.Length, targetLen));

            GCHandle pin = GCHandle.Alloc(payload, GCHandleType.Pinned);
            try
            {
                _writeEvent.Reset();
                NativeOverlapped ov = new NativeOverlapped();
                ov.EventHandle = _writeEvent.SafeWaitHandle.DangerousGetHandle();
                uint written;
                bool ok = Native.WriteFile(_handle, pin.AddrOfPinnedObject(), (uint)payload.Length, out written, ref ov);
                if (!ok)
                {
                    int err = Marshal.GetLastWin32Error();
                    if (err == Native.ERROR_IO_PENDING)
                    {
                        uint waitRc = Native.WaitForSingleObject(ov.EventHandle, 500);
                        if (waitRc == Native.WAIT_OBJECT_0)
                        {
                            if (Native.GetOverlappedResult(_handle, ref ov, out written, false)) return;
                            err = Marshal.GetLastWin32Error();
                        }
                        else
                        {
                            Native.CancelIoEx(_handle, ref ov);
                            Native.GetOverlappedResult(_handle, ref ov, out written, true);
                            throw new IOException("WriteFile timeout");
                        }
                    }
                    if (err == Native.ERROR_DEVICE_NOT_CONNECTED || err == Native.ERROR_GEN_FAILURE) return;
                    if (Native.HidD_SetOutputReport(_handle, payload, (uint)payload.Length)) return;
                    throw new IOException(string.Format("WriteFile failed (WinError {0})", err));
                }
            }
            finally
            {
                pin.Free();
            }
        }

        public byte[] ReadReport(int timeoutMs)
        {
            if (_disposed || _handle == IntPtr.Zero) return null;
            int inLen = Math.Max(Info.InputReportLen, 20);
            byte[] buf = new byte[inLen];
            GCHandle pin = GCHandle.Alloc(buf, GCHandleType.Pinned);
            try
            {
                _readEvent.Reset();
                NativeOverlapped ov = new NativeOverlapped();
                ov.EventHandle = _readEvent.SafeWaitHandle.DangerousGetHandle();
                uint readBytes;
                bool ok = Native.ReadFile(_handle, pin.AddrOfPinnedObject(), (uint)buf.Length, out readBytes, ref ov);
                if (ok)
                {
                    byte[] copy = new byte[readBytes];
                    Buffer.BlockCopy(buf, 0, copy, 0, (int)readBytes);
                    return copy;
                }

                int err = Marshal.GetLastWin32Error();
                if (err != Native.ERROR_IO_PENDING) return null;

                uint waitRc = Native.WaitForSingleObject(ov.EventHandle, (uint)Math.Max(1, timeoutMs));
                if (waitRc == Native.WAIT_OBJECT_0)
                {
                    if (Native.GetOverlappedResult(_handle, ref ov, out readBytes, false) && readBytes > 0)
                    {
                        byte[] copy = new byte[readBytes];
                        Buffer.BlockCopy(buf, 0, copy, 0, (int)readBytes);
                        return copy;
                    }
                    return null;
                }

                Native.CancelIoEx(_handle, ref ov);
                Native.GetOverlappedResult(_handle, ref ov, out readBytes, true);
                return null;
            }
            finally
            {
                pin.Free();
            }
        }

        public byte[] ReadReportBlocking(ManualResetEvent stopEvent, out bool stoppedOrFailed)
        {
            stoppedOrFailed = false;
            if (_disposed || _handle == IntPtr.Zero) { stoppedOrFailed = true; return null; }

            int inLen = Math.Max(Info.InputReportLen, 20);
            byte[] buf = new byte[inLen];
            GCHandle pin = GCHandle.Alloc(buf, GCHandleType.Pinned);
            try
            {
                _readEvent.Reset();
                NativeOverlapped ov = new NativeOverlapped();
                ov.EventHandle = _readEvent.SafeWaitHandle.DangerousGetHandle();
                uint readBytes;
                bool ok = Native.ReadFile(_handle, pin.AddrOfPinnedObject(), (uint)buf.Length, out readBytes, ref ov);
                if (ok)
                {
                    byte[] copy = new byte[readBytes];
                    Buffer.BlockCopy(buf, 0, copy, 0, (int)readBytes);
                    return copy;
                }

                int err = Marshal.GetLastWin32Error();
                if (err != Native.ERROR_IO_PENDING) { stoppedOrFailed = true; return null; }

                IntPtr[] waitHandles = new IntPtr[]
                {
                    ov.EventHandle,
                    stopEvent.SafeWaitHandle.DangerousGetHandle()
                };
                uint rc = Native.WaitForMultipleObjects(2, waitHandles, false, Native.INFINITE);
                if (rc == Native.WAIT_OBJECT_0)
                {
                    if (Native.GetOverlappedResult(_handle, ref ov, out readBytes, false) && readBytes > 0)
                    {
                        byte[] copy = new byte[readBytes];
                        Buffer.BlockCopy(buf, 0, copy, 0, (int)readBytes);
                        return copy;
                    }
                    stoppedOrFailed = true;
                    return null;
                }

                Native.CancelIoEx(_handle, ref ov);
                Native.GetOverlappedResult(_handle, ref ov, out readBytes, true);
                stoppedOrFailed = true;
                return null;
            }
            finally
            {
                pin.Free();
            }
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            if (_handle != IntPtr.Zero)
            {
                Native.CloseHandle(_handle);
                _handle = IntPtr.Zero;
            }
            if (_readEvent != null) { _readEvent.Dispose(); _readEvent = null; }
            if (_writeEvent != null) { _writeEvent.Dispose(); _writeEvent = null; }
        }
    }

    internal static class HidPPEngine
    {
        public const ushort LOGITECH_VID = 0x046D;
        public const byte REPORT_SHORT = 0x10;
        public const byte REPORT_LONG = 0x11;
        public const ushort FEATURE_DEVICE_NAME = 0x0005;
        public const ushort FEATURE_CHANGE_HOST = 0x1814;

        private static readonly HashSet<ushort> ReceiverPids = new HashSet<ushort>(new ushort[]
        {
            0xC52B, 0xC52E, 0xC52F, 0xC531, 0xC532, 0xC534, 0xC537,
            0xC539, 0xC53A, 0xC53D, 0xC53F, 0xC541, 0xC545, 0xC547, 0xC548
        });

        public static List<HidInterfaceInfo> EnumerateInterfaces()
        {
            List<HidInterfaceInfo> list = new List<HidInterfaceInfo>();
            Guid hidGuid;
            Native.HidD_GetHidGuid(out hidGuid);

            IntPtr devInfoSet = Native.SetupDiGetClassDevs(
                ref hidGuid, null, IntPtr.Zero, Native.DIGCF_PRESENT | Native.DIGCF_DEVICEINTERFACE);
            if (devInfoSet == IntPtr.Zero || devInfoSet == Native.INVALID_HANDLE_VALUE) return list;

            try
            {
                uint index = 0;
                while (true)
                {
                    Native.SP_DEVICE_INTERFACE_DATA ifaceData = new Native.SP_DEVICE_INTERFACE_DATA();
                    ifaceData.cbSize = (uint)Marshal.SizeOf(typeof(Native.SP_DEVICE_INTERFACE_DATA));
                    if (!Native.SetupDiEnumDeviceInterfaces(devInfoSet, IntPtr.Zero, ref hidGuid, index, ref ifaceData))
                    {
                        break;
                    }
                    index++;

                    uint reqSize;
                    Native.SetupDiGetDeviceInterfaceDetail(devInfoSet, ref ifaceData, IntPtr.Zero, 0, out reqSize, IntPtr.Zero);
                    if (reqSize <= 4) continue;

                    IntPtr detailBuf = Marshal.AllocHGlobal((int)reqSize);
                    try
                    {
                        Marshal.WriteInt32(detailBuf, 0, IntPtr.Size == 8 ? 8 : 6);
                        uint dummy;
                        if (!Native.SetupDiGetDeviceInterfaceDetail(devInfoSet, ref ifaceData, detailBuf, reqSize, out dummy, IntPtr.Zero))
                        {
                            continue;
                        }
                        string path = Marshal.PtrToStringUni(new IntPtr(detailBuf.ToInt64() + 4));
                        HidInterfaceInfo info = ProbePathMetadata(path);
                        if (info != null) list.Add(info);
                    }
                    finally
                    {
                        Marshal.FreeHGlobal(detailBuf);
                    }
                }
            }
            finally
            {
                Native.SetupDiDestroyDeviceInfoList(devInfoSet);
            }

            list.Sort(delegate(HidInterfaceInfo a, HidInterfaceInfo b)
            {
                int sa = a.OutputReportLen == 20 ? 0 : 1;
                int sb = b.OutputReportLen == 20 ? 0 : 1;
                if (sa != sb) return sa.CompareTo(sb);
                return string.Compare(a.Path, b.Path, StringComparison.OrdinalIgnoreCase);
            });
            return list;
        }

        private static HidInterfaceInfo ProbePathMetadata(string path)
        {
            IntPtr h = Native.CreateFile(
                path, 0, Native.FILE_SHARE_READ | Native.FILE_SHARE_WRITE,
                IntPtr.Zero, Native.OPEN_EXISTING, 0, IntPtr.Zero);
            if (h == IntPtr.Zero || h == Native.INVALID_HANDLE_VALUE) return null;

            try
            {
                Native.HIDD_ATTRIBUTES attrs = new Native.HIDD_ATTRIBUTES();
                attrs.Size = Marshal.SizeOf(typeof(Native.HIDD_ATTRIBUTES));
                if (!Native.HidD_GetAttributes(h, ref attrs)) return null;
                if (attrs.VendorID != LOGITECH_VID) return null;

                IntPtr preparsed;
                if (!Native.HidD_GetPreparsedData(h, out preparsed)) return null;
                Native.HIDP_CAPS caps;
                try
                {
                    if (Native.HidP_GetCaps(preparsed, out caps) != Native.HIDP_STATUS_SUCCESS) return null;
                }
                finally
                {
                    Native.HidD_FreePreparsedData(preparsed);
                }

                if (caps.UsagePage < 0xFF00) return null;
                if (caps.OutputReportByteLength != 7 && caps.OutputReportByteLength != 20) return null;

                StringBuilder sbProd = new StringBuilder(256);
                string prod = Native.HidD_GetProductString(h, sbProd, (uint)(sbProd.Capacity * 2))
                    ? sbProd.ToString().Trim()
                    : string.Format("Logitech 0x{0:X4}", attrs.ProductID);

                StringBuilder sbSer = new StringBuilder(256);
                string ser = Native.HidD_GetSerialNumberString(h, sbSer, (uint)(sbSer.Capacity * 2))
                    ? sbSer.ToString().Trim()
                    : "";

                string lowerPath = path.ToLowerInvariant();
                bool isBle = lowerPath.Contains("bthenum") || lowerPath.Contains("btle") || caps.UsagePage == 0xFF43;

                HidInterfaceInfo info = new HidInterfaceInfo();
                info.Path = path;
                info.VendorId = attrs.VendorID;
                info.ProductId = attrs.ProductID;
                info.ProductName = string.IsNullOrEmpty(prod) ? string.Format("Logitech 0x{0:X4}", attrs.ProductID) : prod;
                info.SerialNumber = ser;
                info.Transport = isBle ? "Bluetooth LE" : "USB Receiver";
                info.UsagePage = caps.UsagePage;
                info.Usage = caps.Usage;
                info.InputReportLen = caps.InputReportByteLength;
                info.OutputReportLen = caps.OutputReportByteLength;
                info.IsReceiver = ReceiverPids.Contains(attrs.ProductID);
                return info;
            }
            finally
            {
                Native.CloseHandle(h);
            }
        }

        /// <summary>
        /// Safe Read-Modify-Write on HID++ 1.0 Receiver Register 0x00 to enable Wireless Notifications (0x000100),
        /// instructing Unifying/Bolt receivers to push hardware 0x41 Device Connection interrupt reports.
        /// </summary>
        public static void EnableReceiverWirelessNotifications(WinHidChannel shortCh)
        {
            if (shortCh.Info.OutputReportLen != 7) return;
            try
            {
                byte[] readCmd = new byte[] { REPORT_SHORT, 0xFF, 0x81, 0x00, 0x00, 0x00, 0x00 };
                shortCh.WriteReport(readCmd);

                byte r0 = 0x00, r1 = 0x01, r2 = 0x00;
                Stopwatch sw = Stopwatch.StartNew();
                while (sw.ElapsedMilliseconds < 250)
                {
                    byte[] resp = shortCh.ReadReport(250 - (int)sw.ElapsedMilliseconds);
                    if (resp == null || resp.Length < 7) break;
                    if (resp[0] == REPORT_SHORT && resp[1] == 0xFF && resp[2] == 0x81 && resp[3] == 0x00)
                    {
                        r0 = resp[4];
                        r1 = (byte)(resp[5] | 0x01);
                        r2 = resp[6];
                        break;
                    }
                }

                byte[] writeCmd = new byte[] { REPORT_SHORT, 0xFF, 0x80, 0x00, r0, r1, r2 };
                shortCh.WriteReport(writeCmd);
                AppLog.Write(string.Format("Enabled receiver 0x41 wireless notifications (PID=0x{0:X4}, reg00={1:X2} {2:X2} {3:X2})",
                    shortCh.Info.ProductId, r0, r1, r2));
            }
            catch (Exception ex)
            {
                AppLog.Write(string.Format("Skipped receiver 0x41 notification register (PID=0x{0:X4}): {1}",
                    shortCh.Info.ProductId, ex.Message));
            }
        }

        private static byte[] Request(
            WinHidChannel ch,
            byte reportId,
            byte devIdx,
            byte featIdx,
            byte funcId,
            byte[] parameters,
            ref byte swIdCounter,
            int timeoutMs,
            bool expectReply)
        {
            byte swId = swIdCounter;
            swIdCounter = (byte)(swIdCounter >= 15 ? 1 : swIdCounter + 1);

            int len = reportId == REPORT_LONG ? 20 : 7;
            byte[] pkt = new byte[len];
            pkt[0] = reportId;
            pkt[1] = devIdx;
            pkt[2] = featIdx;
            pkt[3] = (byte)(((funcId & 0x0F) << 4) | (swId & 0x0F));
            if (parameters != null)
            {
                int copyLen = Math.Min(parameters.Length, len - 4);
                Buffer.BlockCopy(parameters, 0, pkt, 4, copyLen);
            }

            ch.WriteReport(pkt);
            if (!expectReply) return null;

            byte expectedFuncSw = pkt[3];
            Stopwatch sw = Stopwatch.StartNew();
            while (true)
            {
                int rem = timeoutMs - (int)sw.ElapsedMilliseconds;
                if (rem <= 0) return null;
                byte[] resp = ch.ReadReport(rem);
                if (resp == null || resp.Length < 6) continue;
                if (resp[0] != REPORT_SHORT && resp[0] != REPORT_LONG) continue;
                if (resp[1] != devIdx) continue;
                if ((resp[2] == 0xFF || resp[2] == 0x8F) && resp[3] == featIdx && resp[4] == expectedFuncSw) return null;
                if (resp[2] == featIdx && resp[3] == expectedFuncSw) return resp;
            }
        }

        private static string QueryDeviceName(WinHidChannel ch, byte reportId, byte devIdx, ref byte swId)
        {
            byte[] fResp = Request(ch, reportId, devIdx, 0x00, 0x00,
                new byte[] { (byte)(FEATURE_DEVICE_NAME >> 8), (byte)(FEATURE_DEVICE_NAME & 0xFF), 0x00 },
                ref swId, 200, true);
            if (fResp == null || fResp.Length < 5 || fResp[4] == 0) return null;
            byte featIdx = fResp[4];

            byte[] cResp = Request(ch, reportId, devIdx, featIdx, 0x00, null, ref swId, 200, true);
            if (cResp == null || cResp.Length < 5) return null;
            int totalLen = cResp[4];
            if (totalLen <= 0 || totalLen > 64) return null;

            List<byte> nameBytes = new List<byte>();
            while (nameBytes.Count < totalLen)
            {
                byte[] part = Request(ch, reportId, devIdx, featIdx, 0x01,
                    new byte[] { (byte)nameBytes.Count }, ref swId, 200, true);
                if (part == null || part.Length <= 4) break;
                int avail = part.Length - 4;
                int need = totalLen - nameBytes.Count;
                int take = Math.Min(avail, need);
                for (int i = 0; i < take; i++)
                {
                    if (part[4 + i] == 0) goto DoneName;
                    nameBytes.Add(part[4 + i]);
                }
            }
        DoneName:
            string s = Encoding.UTF8.GetString(nameBytes.ToArray()).Trim();
            return string.IsNullOrEmpty(s) ? null : s;
        }

        public static LogitechDevice ProbeSingleSlot(HidInterfaceInfo info, byte devIdx)
        {
            WinHidChannel ch = null;
            try
            {
                ch = new WinHidChannel(info, true);
                byte reportId = info.OutputReportLen == 7 ? REPORT_SHORT : REPORT_LONG;
                byte swId = 0x0A;
                int pingTimeout = info.IsReceiver ? 100 : 220;

                byte[] pingResp = Request(ch, reportId, devIdx, 0x00, 0x01,
                    new byte[] { 0x00, 0x00, 0x5A }, ref swId, pingTimeout, true);
                if (pingResp == null || pingResp.Length < 7 || pingResp[6] != 0x5A || pingResp[4] < 2) return null;

                byte[] chFeatResp = Request(ch, reportId, devIdx, 0x00, 0x00,
                    new byte[] { (byte)(FEATURE_CHANGE_HOST >> 8), (byte)(FEATURE_CHANGE_HOST & 0xFF), 0x00 },
                    ref swId, 220, true);
                if (chFeatResp == null || chFeatResp.Length < 5 || chFeatResp[4] == 0) return null;
                byte chFeatIdx = chFeatResp[4];

                byte[] hostResp = Request(ch, reportId, devIdx, chFeatIdx, 0x00, null, ref swId, 220, true);
                if (hostResp == null || hostResp.Length < 7) return null;
                int numHosts = hostResp[4];
                int curHost = hostResp[5];
                if (numHosts <= 0 || numHosts > 8) return null;

                string devName = QueryDeviceName(ch, reportId, devIdx, ref swId) ?? info.ProductName;
                LogitechDevice d = new LogitechDevice();
                d.Interface = info;
                d.DeviceIndex = devIdx;
                d.Name = devName;
                d.ProtoMajor = pingResp[4];
                d.ProtoMinor = pingResp[5];
                d.ChangeHostFeatureIdx = chFeatIdx;
                d.NumHosts = numHosts;
                d.CurrentHost = curHost;
                d.ReportId = reportId;
                return d;
            }
            catch
            {
                return null;
            }
            finally
            {
                if (ch != null) ch.Dispose();
            }
        }

        public static List<LogitechDevice> DiscoverDevices(out List<string> warnings)
        {
            List<LogitechDevice> found = new List<LogitechDevice>();
            warnings = new List<string>();
            HashSet<string> seen = new HashSet<string>();
            HashSet<string> probedReceivers = new HashSet<string>();

            List<HidInterfaceInfo> ifaces = EnumerateInterfaces();
            foreach (HidInterfaceInfo info in ifaces)
            {
                if (info.IsReceiver && info.OutputReportLen == 7 && probedReceivers.Contains(info.ReceiverGroupKey))
                {
                    continue;
                }
                if (info.IsReceiver) probedReceivers.Add(info.ReceiverGroupKey);

                byte[] devIndices = info.IsReceiver
                    ? new byte[] { 1, 2, 3, 4, 5, 6 }
                    : new byte[] { 0xFF, 0x01 };

                foreach (byte devIdx in devIndices)
                {
                    LogitechDevice d = ProbeSingleSlot(info, devIdx);
                    if (d == null) continue;
                    string dedupe = d.SlotKey + "|" + d.Name;
                    if (seen.Contains(dedupe)) continue;
                    seen.Add(dedupe);
                    found.Add(d);
                    AppLog.Write(string.Format("Cached device: {0} ({1}) [{2} PID=0x{3:X4}] dev=0x{4:X2} ChangeHost=0x{5:X2} ch={6}/{7}",
                        d.Name, d.Kind, info.Transport, info.ProductId, devIdx, d.ChangeHostFeatureIdx, d.CurrentChannel, d.NumHosts));
                    if (!info.IsReceiver && devIdx == 0xFF) break;
                }
            }
            return found;
        }

        public static int? ResolveTargetChannel(LogitechDevice dev, Dictionary<string, int> targets)
        {
            string lowerName = (dev.Name ?? "").ToLowerInvariant();
            string bestKey = null;
            foreach (string key in targets.Keys)
            {
                string lk = key.ToLowerInvariant().Trim();
                if (lk == "mouse" || lk == "keyboard" || lk == "device" || lk == "default" || lk == "*") continue;
                if (lk.Length > 0 && lowerName.Contains(lk))
                {
                    if (bestKey == null || lk.Length > bestKey.Length) bestKey = key;
                }
            }
            if (bestKey != null) return targets[bestKey];

            foreach (KeyValuePair<string, int> kv in targets)
            {
                if (kv.Key.ToLowerInvariant().Trim() == dev.Kind) return kv.Value;
            }
            foreach (KeyValuePair<string, int> kv in targets)
            {
                string lk = kv.Key.ToLowerInvariant().Trim();
                if (lk == "default" || lk == "*") return kv.Value;
            }
            return null;
        }

        public static List<string> FastSwitchCached(
            List<LogitechDevice> cachedDevices,
            Dictionary<string, int> targets,
            HashSet<string> allowedKinds,
            out List<string> warnings)
        {
            Stopwatch sw = Stopwatch.StartNew();
            List<string> switched = new List<string>();
            warnings = new List<string>();

            foreach (LogitechDevice dev in cachedDevices)
            {
                if (allowedKinds != null && allowedKinds.Count > 0 && !allowedKinds.Contains(dev.Kind))
                {
                    continue;
                }
                int? targetChNullable = ResolveTargetChannel(dev, targets);
                if (!targetChNullable.HasValue) continue;
                int targetCh = targetChNullable.Value;
                int target0 = targetCh - 1;
                if (target0 < 0 || target0 >= dev.NumHosts)
                {
                    warnings.Add(string.Format("{0} only supports {1} channels", dev.Name, dev.NumHosts));
                    continue;
                }

                WinHidChannel ch = null;
                try
                {
                    ch = new WinHidChannel(dev.Interface, true);
                    int len = dev.ReportId == REPORT_LONG ? 20 : 7;
                    byte[] pkt = new byte[len];
                    pkt[0] = dev.ReportId;
                    pkt[1] = dev.DeviceIndex;
                    pkt[2] = dev.ChangeHostFeatureIdx;
                    pkt[3] = 0x1A; // func 1 (setCurrentHost) | sw_id 0xA
                    pkt[4] = (byte)target0;
                    ch.WriteReport(pkt);
                    Thread.Sleep(40);

                    string okMsg = string.Format("{0} -> ch {1} ({2}ms)", dev.Name, targetCh, sw.ElapsedMilliseconds);
                    switched.Add(okMsg);
                    AppLog.Write("FastSwitch OK -> " + okMsg);
                }
                catch (Exception ex)
                {
                    string errMsg = string.Format("Switch {0} failed: {1}", dev.Name, ex.Message);
                    warnings.Add(errMsg);
                    AppLog.Write(errMsg);
                }
                finally
                {
                    if (ch != null) ch.Dispose();
                }
            }
            return switched;
        }
    }
}
