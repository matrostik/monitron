param(
  [ValidateSet('read','set','mute','unmute')][string]$Operation = 'read',
  [ValidateSet('volume','brightness','contrast','input','power')][string]$Feature = 'volume',
  [int]$Percent = 0,
  [int]$Value = 0
)
$ErrorActionPreference = 'Stop'
try {
  if ($Value -eq 0 -and $Percent -ne 0) { $Value = $Percent }
  if ($Operation -eq 'set') {
    if ($Feature -in 'volume','brightness','contrast' -and ($Value -lt 0 -or $Value -gt 100)) { throw "$Feature out of range" }
    if ($Feature -eq 'input' -and ($Value -lt 1 -or $Value -gt 255)) { throw "Invalid input port value" }
    if ($Feature -eq 'power' -and ($Value -ne 1 -and $Value -ne 4)) { throw "Invalid power state value" }
  }
  $displays = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID | Where-Object Active)
  if ($displays.Count -ne 1) { throw 'Expected exactly one active display; refusing ambiguous monitor selection.' }
  $maker = -join ($displays[0].ManufacturerName | Where-Object { $_ -ne 0 } | ForEach-Object { [char]$_ })
  if ($Feature -in 'brightness','contrast','input','power' -and $Operation -in 'mute','unmute') { throw 'Only volume can be muted' }
  if ($maker -ne 'GSM') { throw 'The active display is not identified as an LG monitor.' }
  $source = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class MonitorVolume {
  delegate bool Callback(IntPtr h, IntPtr dc, IntPtr rect, IntPtr data);
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct Physical { public IntPtr handle; [MarshalAs(UnmanagedType.ByValTStr,SizeConst=128)] public string description; }
  [DllImport("user32.dll",SetLastError=true)] static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr rect, Callback cb, IntPtr data);
  [DllImport("dxva2.dll",SetLastError=true)] static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr h,out uint n);
  [DllImport("dxva2.dll",SetLastError=true)] static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr h,uint n,[Out] Physical[] p);
  [DllImport("dxva2.dll",SetLastError=true)] static extern bool GetVCPFeatureAndVCPFeatureReply(IntPtr h,byte code,out uint kind,out uint current,out uint max);
  [DllImport("dxva2.dll",SetLastError=true)] static extern bool SetVCPFeature(IntPtr h,byte code,uint value);
  [DllImport("dxva2.dll")] static extern bool DestroyPhysicalMonitors(uint n,Physical[] p);

  const uint ERROR_GRAPHICS_I2C_BUSY = 0xC0262582;
  const uint ERROR_GRAPHICS_VCP_UNSUPPORTED = 0xC0262584;
  const uint ERROR_GRAPHICS_INVALID_COMMAND = 0xC0262588;
  const uint ERROR_GRAPHICS_INVALID_LENGTH = 0xC0262589;
  const uint ERROR_GRAPHICS_CHECKSUM_MISMATCH = 0xC026258B;
  const int POST_WRITE_SETTLE_MS = 150;
  const int MUTE_READ_GAP_MS = 40;
  static readonly int[] RetryDelaysMs = new[] { 80, 120, 180, 250 };

  static string DescribeError(int err) {
    uint uErr = unchecked((uint)err);
    switch (uErr) {
      case ERROR_GRAPHICS_CHECKSUM_MISMATCH: return "DDC/CI checksum mismatch (0xC026258B - corrupted packet over display cable)";
      case ERROR_GRAPHICS_VCP_UNSUPPORTED: return "DDC/CI VCP feature unsupported (0xC0262584)";
      case ERROR_GRAPHICS_INVALID_COMMAND: return "DDC/CI invalid command (0xC0262588)";
      case ERROR_GRAPHICS_INVALID_LENGTH: return "DDC/CI invalid message length (0xC0262589)";
      case ERROR_GRAPHICS_I2C_BUSY: return "DDC/CI I2C bus busy (0xC0262582)";
      default: return err.ToString() + " (0x" + uErr.ToString("X8") + ")";
    }
  }

  static bool ReadVCPWithRetry(IntPtr h, byte code, out uint type, out uint current, out uint max, out int lastError) {
    type = current = max = 0;
    lastError = 0;
    for (int i = 0; i <= RetryDelaysMs.Length; i++) {
      if (GetVCPFeatureAndVCPFeatureReply(h, code, out type, out current, out max)) return true;
      lastError = Marshal.GetLastWin32Error();
      if (unchecked((uint)lastError) == ERROR_GRAPHICS_VCP_UNSUPPORTED) return false;
      if (i < RetryDelaysMs.Length) System.Threading.Thread.Sleep(RetryDelaysMs[i]);
    }
    return false;
  }

  static bool SetVCPWithRetry(IntPtr h, byte code, uint value, out int lastError) {
    lastError = 0;
    for (int i = 0; i <= RetryDelaysMs.Length; i++) {
      if (SetVCPFeature(h, code, value)) return true;
      lastError = Marshal.GetLastWin32Error();
      if (unchecked((uint)lastError) == ERROR_GRAPHICS_VCP_UNSUPPORTED) return false;
      if (i < RetryDelaysMs.Length) System.Threading.Thread.Sleep(RetryDelaysMs[i]);
    }
    return false;
  }

  public static string Run(string operation, string feature, int val) {
    bool isVolume = feature == "volume";
    bool isContinuous = isVolume || feature == "brightness" || feature == "contrast";
    byte code;
    string label;
    if (feature == "volume") {
      code = (byte)0x62;
      label = "Volume";
    } else if (feature == "brightness") {
      code = (byte)0x10;
      label = "Brightness";
    } else if (feature == "contrast") {
      code = (byte)0x12;
      label = "Contrast";
    } else if (feature == "input") {
      code = (byte)0x60;
      label = "Input";
    } else if (feature == "power") {
      code = (byte)0xD6;
      label = "Power";
    } else {
      throw new Exception("Unknown feature " + feature);
    }

    var handles = new List<IntPtr>();
    if (!EnumDisplayMonitors(IntPtr.Zero,IntPtr.Zero,(h,dc,r,d)=>{handles.Add(h);return true;},IntPtr.Zero)) throw new Exception("Display enumeration failed");
    if (handles.Count != 1) throw new Exception("Expected exactly one logical display");
    uint count; if (!GetNumberOfPhysicalMonitorsFromHMONITOR(handles[0],out count) || count != 1) throw new Exception("Expected exactly one physical display");
    var p = new Physical[count]; if(!GetPhysicalMonitorsFromHMONITOR(handles[0],count,p)) throw new Exception("Physical monitor unavailable");
    try {
      uint type,current,max;
      int lastError;
      if(!ReadVCPWithRetry(p[0].handle,code,out type,out current,out max,out lastError)) throw new Exception(label + " read failed: " + DescribeError(lastError));
      if(isContinuous && (type!=1 || max != 100 || current > max)) throw new Exception("Unsupported or unverified " + feature + " range");
      bool set = operation == "set";
      if(set) {
        if(!SetVCPWithRetry(p[0].handle,code,(uint)val,out lastError)) throw new Exception(label + " write failed: " + DescribeError(lastError));
        System.Threading.Thread.Sleep(POST_WRITE_SETTLE_MS);
        if (feature == "input" || feature == "power") {
          if (!ReadVCPWithRetry(p[0].handle,code,out type,out current,out max,out lastError)) {
            current = (uint)val;
          }
        } else {
          if(!ReadVCPWithRetry(p[0].handle,code,out type,out current,out max,out lastError)) throw new Exception(label + " was sent but readback failed: " + DescribeError(lastError));
          if(type!=1 || max!=100 || current>max) throw new Exception(label + " was sent but readback is invalid");
        }
      }
      uint muteType = 0, muteValue = 0, muteMax = 0;
      int muteError = 0;
      // Pause briefly before the follow-up mute read so the DDC/CI bus can settle.
      if (isVolume) System.Threading.Thread.Sleep(MUTE_READ_GAP_MS);
      // Mute (0x8D) only applies to volume; other features report muted as null.
      bool muteAvailable = isVolume && ReadVCPWithRetry(p[0].handle,0x8d,out muteType,out muteValue,out muteMax,out muteError) && muteType==1 && (muteValue==1 || muteValue==2);
      if (operation=="mute" || operation=="unmute") {
        if(!muteAvailable) throw new Exception("Monitor mute is unavailable");
        uint requestedMute = operation=="mute" ? 1u : 2u;
        if(!SetVCPWithRetry(p[0].handle,0x8d,requestedMute,out lastError)) throw new Exception("Mute write failed: " + DescribeError(lastError));
        System.Threading.Thread.Sleep(POST_WRITE_SETTLE_MS);
        if(!ReadVCPWithRetry(p[0].handle,0x8d,out muteType,out muteValue,out muteMax,out lastError) || muteValue!=requestedMute) throw new Exception("Mute was sent but could not be confirmed");
      }
      return "{\"current\":"+current+",\"maximum\":"+max+",\"requested\":"+(set?val.ToString():"null")+",\"muted\":"+(muteAvailable?(muteValue==1?"true":"false"):"null")+"}";
    } finally {DestroyPhysicalMonitors(count,p);}
  }
}
'@
  Add-Type -TypeDefinition $source
  [MonitorVolume]::Run($Operation, $Feature, $Value)
} catch {
  $ex = $_.Exception
  while ($ex.InnerException) { $ex = $ex.InnerException }
  [Console]::Error.WriteLine($ex.Message)
  exit 1
}
