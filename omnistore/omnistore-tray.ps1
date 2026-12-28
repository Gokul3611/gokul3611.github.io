# OmniStore Windows System Tray helper (pure PowerShell NotifyIcon, custom icon, QR auto-close).
param([switch]$Silent)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$daemonDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$exePath = Join-Path $daemonDir "omnistore-daemon.exe"
$cfgPath = Join-Path $daemonDir "config.json"
$logPath = Join-Path $daemonDir "daemon.log"
$qrPath = Join-Path $daemonDir "pairing-qr.png"
$statePath = Join-Path $daemonDir "daemon-state.json"

$script:daemonProc = $null

function New-OmniStoreIcon {
    $bmp = New-Object System.Drawing.Bitmap(64, 64)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)

    function Add-RoundRect($path, $x, $y, $w, $h, $r) {
        $d = $r * 2
        $path.AddArc($x, $y, $d, $d, 180, 90)
        $path.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
        $path.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
        $path.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
        $path.CloseFigure()
    }

    # Deep midnight-slate squircle
    $bgPath = New-Object System.Drawing.Drawing2D.GraphicsPath
    Add-RoundRect $bgPath 2 2 60 60 15
    $bgBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Point(2, 2)),
        (New-Object System.Drawing.Point(62, 62)),
        [System.Drawing.Color]::FromArgb(255, 28, 36, 56),
        [System.Drawing.Color]::FromArgb(255, 9, 13, 22)
    )
    $g.FillPath($bgBrush, $bgPath)

    # Back frosted liquid-glass layer (tucked seamlessly behind primary card at y=24)
    $backPath = New-Object System.Drawing.Drawing2D.GraphicsPath
    Add-RoundRect $backPath 18 14 28 16 4
    $backBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Point(18, 14)),
        (New-Object System.Drawing.Point(46, 30)),
        [System.Drawing.Color]::FromArgb(135, 191, 219, 254),
        [System.Drawing.Color]::FromArgb(120, 59, 130, 246)
    )
    $g.FillPath($backBrush, $backPath)
    $backRimPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(150, 255, 255, 255), 1.2)
    $g.DrawPath($backRimPen, $backPath)

    # Primary titanium off-white vault card
    $cardPath = New-Object System.Drawing.Drawing2D.GraphicsPath
    Add-RoundRect $cardPath 12 24 40 26 7
    $cardBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Point(12, 24)),
        (New-Object System.Drawing.Point(52, 50)),
        [System.Drawing.Color]::FromArgb(255, 255, 255, 255),
        [System.Drawing.Color]::FromArgb(255, 226, 232, 240)
    )
    $g.FillPath($cardBrush, $cardPath)
    $cardRimPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(205, 255, 255, 255), 1.2)
    $g.DrawPath($cardRimPen, $cardPath)

    # Cobalt-indigo focal pill + amber status dot
    $pillPath = New-Object System.Drawing.Drawing2D.GraphicsPath
    Add-RoundRect $pillPath 17 30 12 4 2
    $pillBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 37, 99, 235))
    $g.FillPath($pillBrush, $pillPath)
    $dotBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 245, 158, 11))
    $g.FillEllipse($dotBrush, 43, 30, 4, 4)

    $g.Dispose()
    return [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}

function Get-PairedTokenCount {
    if (-not (Test-Path $statePath)) { return 0 }
    try {
        $json = Get-Content $statePath -Raw | ConvertFrom-Json
        if ($json.tokens -eq $null) { return 0 }
        return @($json.tokens).Count
    } catch { return 0 }
}

function Start-Daemon {
    if ($script:daemonProc -eq $null -or $script:daemonProc.HasExited) {
        $existing = Get-Process -Name "omnistore-daemon" -ErrorAction SilentlyContinue
        if ($existing) { return }
        $script:daemonProc = Start-Process -FilePath $exePath -ArgumentList "--no-browser" -WorkingDirectory $daemonDir -WindowStyle Hidden -RedirectStandardOutput $logPath -RedirectStandardError ($logPath + ".err") -PassThru
    }
}

function Stop-Daemon {
    Get-Process -Name "omnistore-daemon" -ErrorAction SilentlyContinue | Stop-Process -Force
    $script:daemonProc = $null
}

function Show-PairingQR {
    if (-not (Test-Path $qrPath)) {
        $notify.ShowBalloonTip(2500, "OmniStore", "QR image not ready yet. Start the daemon first.", [System.Windows.Forms.ToolTipIcon]::Warning)
        return
    }
    $initialCount = Get-PairedTokenCount
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "OmniStore - Scan to Pair"
    $form.StartPosition = "CenterScreen"
    $form.Size = New-Object System.Drawing.Size(360, 415)
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.TopMost = $true

    $pic = New-Object System.Windows.Forms.PictureBox
    $pic.Image = [System.Drawing.Image]::FromFile($qrPath)
    $pic.SizeMode = "Zoom"
    $pic.Dock = "Top"
    $pic.Height = 320

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = "Scan in OmniStore -> closes automatically once paired"
    $lbl.Dock = "Bottom"
    $lbl.Height = 45
    $lbl.TextAlign = "MiddleCenter"

    # Auto-close QR popup as soon as a new pairing token is written to daemon-state.json
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 500
    $timer.add_Tick({
        if ((Get-PairedTokenCount) -gt $initialCount) {
            $timer.Stop()
            $notify.ShowBalloonTip(2500, "OmniStore", "Phone paired successfully!", [System.Windows.Forms.ToolTipIcon]::Info)
            $form.Close()
        }
    })
    $timer.Start()

    $form.Controls.Add($pic)
    $form.Controls.Add($lbl)
    [void]$form.ShowDialog()
    $timer.Stop()
    $timer.Dispose()
    $pic.Image.Dispose()
}

$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = New-OmniStoreIcon
$notify.Text = "OmniStore Windows Daemon"
$notify.Visible = $true
$notify.add_DoubleClick({ Show-PairingQR })

$menu = New-Object System.Windows.Forms.ContextMenuStrip

$itemStatus = $menu.Items.Add("Status: Checking...")
$itemStatus.Enabled = $false
$menu.Items.Add("-") | Out-Null

$itemQR = $menu.Items.Add("Show Pairing QR Code")
$itemQR.add_Click({ Show-PairingQR })

$itemInfo = $menu.Items.Add("Copy Pairing URI")
$itemInfo.add_Click({
    if (Test-Path $logPath) {
        $raw = Get-Content $logPath -Raw
        if ($raw -match "(omnistore://pair\?[^\s]+)") {
            [System.Windows.Forms.Clipboard]::SetText($Matches[1])
            $notify.ShowBalloonTip(2000, "OmniStore", "Pairing URI copied to clipboard.", [System.Windows.Forms.ToolTipIcon]::Info)
        } else {
            $notify.ShowBalloonTip(2000, "OmniStore", "Pairing URI not found in log yet.", [System.Windows.Forms.ToolTipIcon]::Warning)
        }
    } else {
        $notify.ShowBalloonTip(2000, "OmniStore", "Daemon log not found yet.", [System.Windows.Forms.ToolTipIcon]::Warning)
    }
})

$itemFirewall = $menu.Items.Add("Fix network access")
$itemFirewall.add_Click({
    $fwScript = Join-Path $daemonDir "setup-firewall.ps1"
    if (Test-Path $fwScript) {
        Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$fwScript`""
        $notify.ShowBalloonTip(2000, "OmniStore", "Network access ready.", [System.Windows.Forms.ToolTipIcon]::Info)
    }
})

$itemChangePin = $menu.Items.Add("Change PIN")
$itemChangePin.add_Click({
    Add-Type -AssemblyName Microsoft.VisualBasic
    $newPin = [Microsoft.VisualBasic.Interaction]::InputBox("Enter a new 6-digit PIN (PC-only):", "OmniStore - Change PIN", "")
    if ($newPin -match "^\d{6}$") {
        $cfg = if (Test-Path $cfgPath) { [System.IO.File]::ReadAllText($cfgPath).TrimStart([char]0xFEFF) | ConvertFrom-Json } else { [pscustomobject]@{ listenAddr = ":8443"; roots = @($env:USERPROFILE) } }
        $cfg | Add-Member -NotePropertyName "pin" -NotePropertyValue $newPin -Force
        [System.IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
        Stop-Daemon
        Start-Daemon
        $notify.ShowBalloonTip(2500, "OmniStore", "PIN updated to $newPin", [System.Windows.Forms.ToolTipIcon]::Info)
    } elseif ($newPin -ne "") {
        [System.Windows.Forms.MessageBox]::Show("PIN must be exactly 6 digits.", "OmniStore") | Out-Null
    }
})

$itemResetPin = $menu.Items.Add("Reset PIN (Forgot PIN)")
$itemResetPin.add_Click({
    $confirm = [System.Windows.Forms.MessageBox]::Show("Generate a new PIN and disconnect all paired phones?", "OmniStore - Reset PIN", [System.Windows.Forms.MessageBoxButtons]::YesNo)
    if ($confirm -eq [System.Windows.Forms.DialogResult]::Yes) {
        Stop-Daemon
        Start-Process -FilePath $exePath -ArgumentList "--reset-pin" -WorkingDirectory $daemonDir -Wait -WindowStyle Hidden
        $cfg = [System.IO.File]::ReadAllText($cfgPath).TrimStart([char]0xFEFF) | ConvertFrom-Json
        Start-Daemon
        $notify.ShowBalloonTip(4000, "OmniStore", "New PIN: $($cfg.pin). Previous devices disconnected.", [System.Windows.Forms.ToolTipIcon]::Info)
    }
})

$itemFolders = $menu.Items.Add("Choose Shared Folders")
$itemFolders.add_Click({
    $roots = New-Object System.Collections.Generic.List[string]
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Select a folder to share with OmniStore"
    $dlg.SelectedPath = $env:USERPROFILE
    do {
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK -and $dlg.SelectedPath) {
            if (-not $roots.Contains($dlg.SelectedPath)) { $roots.Add($dlg.SelectedPath) }
        }
        $more = [System.Windows.Forms.MessageBox]::Show("Add another folder?", "OmniStore Shared Folders", [System.Windows.Forms.MessageBoxButtons]::YesNo)
    } while ($more -eq [System.Windows.Forms.DialogResult]::Yes)
    if ($roots.Count -gt 0) {
        $cfg = if (Test-Path $cfgPath) { [System.IO.File]::ReadAllText($cfgPath).TrimStart([char]0xFEFF) | ConvertFrom-Json } else { [pscustomobject]@{ listenAddr = ":8443" } }
        $cfg | Add-Member -NotePropertyName "roots" -NotePropertyValue $roots.ToArray() -Force
        [System.IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
        Stop-Daemon
        Start-Daemon
        $notify.ShowBalloonTip(2500, "OmniStore", "Shared $($roots.Count) folder(s).", [System.Windows.Forms.ToolTipIcon]::Info)
    }
})

$script:lastTokenCount = Get-PairedTokenCount
$connTimer = New-Object System.Windows.Forms.Timer
$connTimer.Interval = 3000
$connTimer.add_Tick({
    $running = [bool](Get-Process -Name "omnistore-daemon" -ErrorAction SilentlyContinue)
    if ($running) {
        $itemStatus.Text = "Status: Running"
        $notify.Text = "OmniStore: Running"
    } else {
        $itemStatus.Text = "Status: Stopped"
        $notify.Text = "OmniStore: Stopped"
    }
    $now = Get-PairedTokenCount
    if ($now -gt $script:lastTokenCount) {
        $notify.ShowBalloonTip(3000, "OmniStore", "Phone connected to this PC.", [System.Windows.Forms.ToolTipIcon]::Info)
    }
    $script:lastTokenCount = $now
})
$connTimer.Start()

$itemStart = $menu.Items.Add("Start Daemon")
$itemStart.add_Click({ Start-Daemon; $notify.ShowBalloonTip(1500, "OmniStore", "Daemon started.", [System.Windows.Forms.ToolTipIcon]::Info) })

$itemStop = $menu.Items.Add("Stop Daemon")
$itemStop.add_Click({ Stop-Daemon; $notify.ShowBalloonTip(1500, "OmniStore", "Daemon stopped.", [System.Windows.Forms.ToolTipIcon]::Info) })

$itemConfig = $menu.Items.Add("Open config.json")
$itemConfig.add_Click({ if (Test-Path $cfgPath) { Start-Process notepad.exe $cfgPath } })

$menu.Items.Add("-") | Out-Null

$itemExit = $menu.Items.Add("Exit")
$itemExit.add_Click({
    Stop-Daemon
    $notify.Visible = $false
    [System.Windows.Forms.Application]::Exit()
})

$notify.ContextMenuStrip = $menu
Start-Daemon
if (-not $Silent) {
    $notify.ShowBalloonTip(2000, "OmniStore", "Running in system tray. Right-click for QR & options.", [System.Windows.Forms.ToolTipIcon]::Info)
}

[System.Windows.Forms.Application]::Run()
