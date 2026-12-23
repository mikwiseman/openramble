# What windows.mjs needs of Windows itself: a photograph of the screen, a key held down, a sentence said aloud.
param([string]$Deed, [string]$What)

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Ramble -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
[DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool repaint);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
[DllImport("user32.dll")] public static extern IntPtr FindWindow(string kind, string title);
'@

function Hold([bool]$down) {
    # Right Ctrl: an extended key, as a keyboard sends it.
    [Ramble.Win]::keybd_event(0xA3, 0x1D, $(if ($down) { 1 } else { 3 }), [UIntPtr]::Zero)
}

function Say([string]$sound) {
    (New-Object System.Media.SoundPlayer $sound).PlaySync()
}

switch ($Deed) {
    photo {
        $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $picture = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
        [System.Drawing.Graphics]::FromImage($picture).CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
        $picture.Save($What, [System.Drawing.Imaging.ImageFormat]::Png)
    }
    say { Say $What }
    front {
        $window = [Ramble.Win]::FindWindow([NullString]::Value, $What)
        [void][Ramble.Win]::SetForegroundWindow($window)
    }
    place {
        $x, $y, $width, $height = $What -split ','
        [void][Ramble.Win]::MoveWindow([Ramble.Win]::FindWindow([NullString]::Value, 'Ramble'), $x, $y, $width, $height, $true)
    }
    dictate {
        # Into whatever window is in front, as a person does it.
        Hold $true
        Start-Sleep -Milliseconds 700
        Say $What
        Start-Sleep -Milliseconds 400
        Hold $false
    }
    dark {
        $colours = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
        foreach ($name in 'AppsUseLightTheme', 'SystemUsesLightTheme') { Set-ItemProperty $colours $name ([int]($What -ne 'on')) }
    }
}
