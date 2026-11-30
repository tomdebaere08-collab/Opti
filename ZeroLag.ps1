<#
  ZeroLag - Optimiseur reseau, latence et peripheriques pour Fortnite (PC Windows 10/11)
  Outil independant, non affilie a Epic Games.

  Chaque reglage modifie est sauvegarde (valeur d'origine) dans
  %LOCALAPPDATA%\ZeroLag\sauvegarde.json et peut etre annule depuis l'onglet "Restauration".
#>

# ---------------------------------------------------------------------------
#  Elevation administrateur + STA (obligatoire pour WPF)
# ---------------------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -or [Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`""
    )
    exit
}

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
trap {
    [System.Windows.MessageBox]::Show("ZeroLag n'a pas pu demarrer :`n$($_.Exception.Message)", 'ZeroLag', 'OK', 'Error') | Out-Null
    exit 1
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ZlNative {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint action, uint uiParam, IntPtr pvParam, uint winIni);
    [DllImport("user32.dll", EntryPoint = "SystemParametersInfo", SetLastError = true)]
    public static extern bool SystemParametersInfoArr(uint action, uint uiParam, int[] pvParam, uint winIni);
}
'@

$script:AppName   = 'ZeroLag'
$script:DataDir   = Join-Path $env:LOCALAPPDATA 'ZeroLag'
$script:StateFile = Join-Path $script:DataDir 'sauvegarde.json'
$script:FnExeName = 'FortniteClient-Win64-Shipping.exe'
$script:FnIni     = Join-Path $env:LOCALAPPDATA 'FortniteGame\Saved\Config\WindowsClient\GameUserSettings.ini'
$script:IniBackup = Join-Path $script:DataDir 'GameUserSettings.ini.original'
if (-not (Test-Path $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }

# ---------------------------------------------------------------------------
#  Sauvegarde / etat
# ---------------------------------------------------------------------------
function ConvertTo-HashtableDeep($o) {
    if ($null -eq $o) { return $null }
    if ($o -is [System.Management.Automation.PSCustomObject]) {
        $h = @{}
        foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = ConvertTo-HashtableDeep $p.Value }
        return $h
    }
    if ($o -is [System.Collections.IEnumerable] -and $o -isnot [string]) {
        $arr = @()
        foreach ($i in $o) { $arr += , (ConvertTo-HashtableDeep $i) }
        return , $arr
    }
    return $o
}

function Load-State {
    $script:State = @{ Registry = @{}; Extras = @{} }
    if (Test-Path $script:StateFile) {
        try {
            $loaded = ConvertTo-HashtableDeep (Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json)
            if ($loaded.Registry) { $script:State.Registry = $loaded.Registry }
            if ($loaded.Extras)   { $script:State.Extras   = $loaded.Extras }
        } catch { }
    }
}

function Save-State {
    $script:State | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:StateFile -Encoding UTF8
}

function Set-Reg {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord')
    $key = "$Path|$Name"
    if (-not $script:State.Registry.ContainsKey($key)) {
        $entry = @{ Path = $Path; Name = $Name; Exists = $false; Value = $null; Type = $null }
        if (Test-Path -LiteralPath $Path) {
            $item = Get-Item -LiteralPath $Path
            if ($item.GetValueNames() -contains $Name) {
                $entry.Exists = $true
                $entry.Value  = $item.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
                $entry.Type   = $item.GetValueKind($Name).ToString()
            }
        }
        $script:State.Registry[$key] = $entry
    }
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

function Restore-RegEntry($e) {
    if ($e.Exists) {
        if (-not (Test-Path -LiteralPath $e.Path)) { New-Item -Path $e.Path -Force | Out-Null }
        $v = $e.Value
        switch ($e.Type) {
            'DWord'       { $v = [int]$v }
            'QWord'       { $v = [long]$v }
            'Binary'      { $v = [byte[]]$v }
            'MultiString' { $v = [string[]]$v }
            default       { $v = [string]$v }
        }
        New-ItemProperty -LiteralPath $e.Path -Name $e.Name -Value $v -PropertyType $e.Type -Force | Out-Null
    } elseif (Test-Path -LiteralPath $e.Path) {
        Remove-ItemProperty -LiteralPath $e.Path -Name $e.Name -ErrorAction SilentlyContinue
    }
}

function Remember-Extra([string]$Name, $Value) {
    if (-not $script:State.Extras.ContainsKey($Name)) { $script:State.Extras[$Name] = $Value }
}

# ---------------------------------------------------------------------------
#  Utilitaires systeme
# ---------------------------------------------------------------------------
function Get-ActiveAdapters {
    @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })
}

function Test-IsWifi($a) {
    ($a.PhysicalMediaType -match '802\.11') -or ($a.NdisPhysicalMedium -eq 9) -or ($a.InterfaceDescription -match 'Wi-?Fi|Wireless|WLAN')
}

function Get-FortniteExe {
    $dat = Join-Path $env:ProgramData 'Epic\UnrealEngineLauncher\LauncherInstalled.dat'
    if (Test-Path $dat) {
        try {
            $json = Get-Content -LiteralPath $dat -Raw | ConvertFrom-Json
            $fn = $json.InstallationList | Where-Object { $_.AppName -eq 'Fortnite' } | Select-Object -First 1
            if ($fn) {
                $exe = Join-Path $fn.InstallLocation "FortniteGame\Binaries\Win64\$($script:FnExeName)"
                if (Test-Path $exe) { return $exe }
            }
        } catch { }
    }
    $default = Join-Path $env:ProgramFiles "Epic Games\Fortnite\FortniteGame\Binaries\Win64\$($script:FnExeName)"
    if (Test-Path $default) { return $default }
    return $null
}

function Require-FortniteExe {
    $exe = Get-FortniteExe
    if (-not $exe) { throw "Fortnite introuvable sur ce PC, etape ignoree." }
    return $exe
}

function Test-FortniteRunning {
    [bool](Get-Process -Name 'FortniteClient-Win64-Shipping' -ErrorAction SilentlyContinue)
}

function Get-ActiveSchemeGuid {
    $out = powercfg /getactivescheme | Out-String
    if ($out -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') { return $matches[1] }
    return $null
}

function Sync-InputFromRegistry {
    $m = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Mouse'
    $k = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Keyboard'
    [ZlNative]::SystemParametersInfoArr(0x0004, 0, [int[]]@([int]$m.MouseThreshold1, [int]$m.MouseThreshold2, [int]$m.MouseSpeed), 3) | Out-Null
    [ZlNative]::SystemParametersInfo(0x0071, 0, [IntPtr][int]$m.MouseSensitivity, 3) | Out-Null
    [ZlNative]::SystemParametersInfo(0x0017, [uint32]$k.KeyboardDelay, [IntPtr]::Zero, 3) | Out-Null
    [ZlNative]::SystemParametersInfo(0x000B, [uint32]$k.KeyboardSpeed, [IntPtr]::Zero, 3) | Out-Null
}

function Read-TextFilePreserve([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $enc = New-Object Text.UnicodeEncoding($false, $true) }
    elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $enc = New-Object Text.UTF8Encoding($true) }
    else { $enc = New-Object Text.UTF8Encoding($false) }
    $text = [IO.File]::ReadAllText($Path, $enc)
    return @{ Encoding = $enc; Lines = [Collections.Generic.List[string]]($text -split "`r?`n") }
}

function Set-IniValue($Lines, [string]$Section, [string]$Key, [string]$Value) {
    $header = "[$Section]"
    $start = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i].Trim() -eq $header) { $start = $i; break } }
    if ($start -lt 0) {
        $Lines.Add(''); $Lines.Add($header); $Lines.Add("$Key=$Value")
        return
    }
    $end = $Lines.Count
    for ($i = $start + 1; $i -lt $Lines.Count; $i++) { if ($Lines[$i].Trim().StartsWith('[')) { $end = $i; break } }
    for ($i = $start + 1; $i -lt $end; $i++) {
        if ($Lines[$i] -match ('^\s*' + [regex]::Escape($Key) + '\s*=')) { $Lines[$i] = "$Key=$Value"; return }
    }
    $Lines.Insert($start + 1, "$Key=$Value")
}

function Measure-Ping([string]$Target, [int]$Count = 8) {
    $ping = New-Object System.Net.NetworkInformation.Ping
    $times = New-Object System.Collections.Generic.List[int]
    $lost = 0
    for ($i = 0; $i -lt $Count; $i++) {
        try {
            $r = $ping.Send($Target, 1000)
            if ($r.Status -eq 'Success') { $times.Add([int]$r.RoundtripTime) } else { $lost++ }
        } catch { $lost++ }
        Update-UI
    }
    if ($times.Count -eq 0) { return $null }
    $jitter = 0
    if ($times.Count -gt 1) {
        $sum = 0
        for ($i = 1; $i -lt $times.Count; $i++) { $sum += [math]::Abs($times[$i] - $times[$i - 1]) }
        $jitter = [math]::Round($sum / ($times.Count - 1), 1)
    }
    [pscustomobject]@{
        Avg    = [math]::Round(($times | Measure-Object -Average).Average, 0)
        Min    = ($times | Measure-Object -Minimum).Minimum
        Jitter = $jitter
        Loss   = [math]::Round(100 * $lost / $Count, 0)
    }
}

# ---------------------------------------------------------------------------
#  Catalogue des optimisations
# ---------------------------------------------------------------------------
$MMCSS = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
$TcpIf = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'

$script:Tweaks = @(
    # ----------------------------- RESEAU -----------------------------
    @{ Tab = 'Network'; Recommended = $true; Name = 'Desactiver le bridage reseau multimedia'
       Desc = 'NetworkThrottlingIndex = off : Windows ne limite plus le trafic reseau quand un son ou une video joue.'
       Apply = {
           Set-Reg $MMCSS 'NetworkThrottlingIndex' -1
           Set-Reg $MMCSS 'SystemResponsiveness' 10
       } }
    @{ Tab = 'Network'; Recommended = $true; Name = 'Desactiver l''algorithme de Nagle (TCP)'
       Desc = 'Envoi immediat des petits paquets TCP. Fortnite joue en UDP : effet surtout sur le lobby, le chat vocal et les services.'
       Apply = {
           foreach ($a in Get-ActiveAdapters) {
               $p = Join-Path $TcpIf $a.InterfaceGuid
               Set-Reg $p 'TcpAckFrequency' 1
               Set-Reg $p 'TCPNoDelay' 1
           }
       } }
    @{ Tab = 'Network'; Recommended = $true; Name = 'Priorite QoS (DSCP 46) pour Fortnite'
       Desc = 'Marque les paquets du jeu comme prioritaires. Utile si ta box/routeur gere la QoS (sinon sans effet, mais sans risque).'
       Apply = {
           Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\QoS' 'Do not use NLA' '1' 'String'
           Get-NetQosPolicy -Name 'ZeroLag-Fortnite' -ErrorAction SilentlyContinue | Remove-NetQosPolicy -Confirm:$false
           New-NetQosPolicy -Name 'ZeroLag-Fortnite' -AppPathNameMatchCondition $script:FnExeName -DSCPAction 46 `
               -NetworkProfile All -IPProtocolMatchCondition Both | Out-Null
           $script:State.Extras['Qos'] = $true
       } }
    @{ Tab = 'Network'; Recommended = $true; Name = 'Parametres TCP globaux sains'
       Desc = 'Remet l''auto-reglage TCP et le RSS (repartition reseau sur les coeurs CPU) a leurs valeurs optimales.'
       Apply = {
           netsh int tcp set global autotuninglevel=normal | Out-Null
           netsh int tcp set global rss=enabled | Out-Null
       } }
    @{ Tab = 'Network'; Recommended = $true; Name = 'Carte reseau : pas de mise en veille'
       Desc = 'Empeche Windows d''eteindre la carte reseau pour economiser l''energie (micro-coupures).'
       Apply = {
           foreach ($a in Get-ActiveAdapters) {
               $pm = Get-NetAdapterPowerManagement -Name $a.Name -ErrorAction SilentlyContinue
               if ($pm -and "$($pm.AllowComputerToTurnOffDevice)" -in @('Enabled', 'Disabled')) {
                   if (-not $script:State.Extras.ContainsKey('NicPower')) { $script:State.Extras['NicPower'] = @{} }
                   if (-not $script:State.Extras.NicPower.ContainsKey($a.Name)) { $script:State.Extras.NicPower[$a.Name] = "$($pm.AllowComputerToTurnOffDevice)" }
                   Set-NetAdapterPowerManagement -Name $a.Name -AllowComputerToTurnOffDevice Disabled -ErrorAction Stop
               }
           }
       } }
    @{ Tab = 'Network'; Recommended = $false; Name = 'Ethernet : desactiver l''Ethernet economique (EEE)'
       Desc = 'Supprime une source de latence variable sur cable. La connexion se coupe 2 a 5 secondes pendant l''application.'
       Apply = {
           foreach ($a in Get-ActiveAdapters | Where-Object { -not (Test-IsWifi $_) }) {
               $p = Get-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword '*EEE' -ErrorAction SilentlyContinue
               if ($p) {
                   if (-not $script:State.Extras.ContainsKey('NicEee')) { $script:State.Extras['NicEee'] = @{} }
                   if (-not $script:State.Extras.NicEee.ContainsKey($a.Name)) { $script:State.Extras.NicEee[$a.Name] = "$(@($p.RegistryValue)[0])" }
                   Set-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword '*EEE' -RegistryValue 0
               }
           }
       } }
    @{ Tab = 'Network'; Recommended = $false; Name = 'DNS rapide Cloudflare (1.1.1.1)'
       Desc = 'Accelere la connexion aux services Epic. Ne change PAS le ping en partie (le DNS n''intervient pas pendant le jeu).'
       Apply = {
           if (-not $script:State.Extras.ContainsKey('Dns')) { $script:State.Extras['Dns'] = @{} }
           foreach ($a in Get-ActiveAdapters) {
               $k = [string]$a.InterfaceIndex
               if (-not $script:State.Extras.Dns.ContainsKey($k)) {
                   $ns = (Get-ItemProperty -LiteralPath (Join-Path $TcpIf $a.InterfaceGuid) -ErrorAction SilentlyContinue).NameServer
                   $servers = @((Get-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -AddressFamily IPv4).ServerAddresses)
                   $script:State.Extras.Dns[$k] = @{ Static = [bool]$ns; Servers = $servers }
               }
               Set-DnsClientServerAddress -InterfaceIndex $a.InterfaceIndex -ServerAddresses @('1.1.1.1', '1.0.0.1')
           }
           ipconfig /flushdns | Out-Null
       } }

    # ------------------------ SYSTEME / LATENCE ------------------------
    @{ Tab = 'System'; Recommended = $true; Name = 'Plan d''alimentation Performances ultimes'
       Desc = 'Le processeur reste a pleine frequence : moins de micro-saccades. (Plan Hautes performances si indisponible.)'
       Apply = {
           Remember-Extra 'PowerScheme' (Get-ActiveSchemeGuid)
           $guid = $null
           $list = powercfg /list | Out-String
           if ($script:State.Extras.UltimateGuid -and $list -match [regex]::Escape($script:State.Extras.UltimateGuid)) {
               $guid = $script:State.Extras.UltimateGuid
           } else {
               $out = cmd /c "powercfg -duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61 2>&1" | Out-String
               if ($out -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
                   $guid = $matches[1]; $script:State.Extras['UltimateGuid'] = $guid
               }
           }
           if (-not $guid) { $guid = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'; Write-Log '   Performances ultimes indisponible : plan Hautes performances.' }
           powercfg /setactive $guid | Out-Null
           if ($LASTEXITCODE -ne 0) { throw 'Windows a refuse de changer de plan (PC portable en veille moderne ?).' }
       } }
    @{ Tab = 'System'; Recommended = $true; Name = 'Mode Jeu Windows active'
       Desc = 'Windows donne la priorite au jeu au premier plan et suspend les mises a jour pendant la partie.'
       Apply = {
           Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled' 1
           Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AllowAutoGameMode' 1
       } }
    @{ Tab = 'System'; Recommended = $true; Name = 'Desactiver l''enregistrement en arriere-plan (Game DVR)'
       Desc = 'La Xbox Game Bar n''enregistre plus en continu : moins de charge GPU/disque et d''input lag.'
       Apply = {
           Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
           Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
       } }
    @{ Tab = 'System'; Recommended = $true; Name = 'Priorite planificateur pour les jeux (MMCSS)'
       Desc = 'Les taches marquees "Games" obtiennent la priorite CPU/GPU la plus haute.'
       Apply = {
           $g = Join-Path $MMCSS 'Tasks\Games'
           Set-Reg $g 'GPU Priority' 8
           Set-Reg $g 'Priority' 6
           Set-Reg $g 'Scheduling Category' 'High' 'String'
           Set-Reg $g 'SFIO Priority' 'High' 'String'
       } }
    @{ Tab = 'System'; Recommended = $false; Name = 'Planification GPU acceleree materielle (HAGS)'
       Desc = 'Peut reduire la latence sur cartes recentes (GTX 1000+/RX 5000+). Necessite un redemarrage. A tester.'
       Restart = $true
       Apply = { Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 2 } }
    @{ Tab = 'System'; Recommended = $true; Name = 'Nettoyer fichiers temporaires et logs Fortnite'
       Desc = 'Vide %TEMP%, Windows\Temp, logs et rapports de crash Fortnite. Le cache des shaders est conserve (evite les saccades).'
       Apply = {
           $paths = @($env:TEMP, (Join-Path $env:windir 'Temp'),
                      (Join-Path $env:LOCALAPPDATA 'FortniteGame\Saved\Logs'),
                      (Join-Path $env:LOCALAPPDATA 'CrashReportClient'))
           $freed = 0
           foreach ($p in $paths) {
               if (-not (Test-Path -LiteralPath $p)) { continue }
               foreach ($it in Get-ChildItem -LiteralPath $p -Force -ErrorAction SilentlyContinue) {
                   $size = 0
                   try { $size = (Get-ChildItem -LiteralPath $it.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } catch { }
                   if ($it -is [IO.FileInfo]) { $size = $it.Length }
                   try { Remove-Item -LiteralPath $it.FullName -Recurse -Force -ErrorAction Stop; $freed += $size } catch { }
               }
           }
           Write-Log ('   {0:N0} Mo liberes' -f ($freed / 1MB))
       } }

    # ------------------------ SOURIS & CLAVIER ------------------------
    @{ Tab = 'Input'; Recommended = $true; Name = 'Desactiver l''acceleration souris (precision du pointeur)'
       Desc = 'Le curseur bouge toujours de la meme distance pour un meme geste : visee et menus constants.'
       Apply = {
           $m = 'HKCU:\Control Panel\Mouse'
           Set-Reg $m 'MouseSpeed' '0' 'String'
           Set-Reg $m 'MouseThreshold1' '0' 'String'
           Set-Reg $m 'MouseThreshold2' '0' 'String'
           Sync-InputFromRegistry
       } }
    @{ Tab = 'Input'; Recommended = $true; Name = 'Vitesse du pointeur Windows a 6/11 (1:1)'
       Desc = 'Seule valeur sans saut de pixels. Regle ta vitesse avec le DPI de ta souris, pas avec Windows.'
       Apply = {
           Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseSensitivity' '10' 'String'
           Sync-InputFromRegistry
       } }
    @{ Tab = 'Input'; Recommended = $true; Name = 'Repetition clavier la plus rapide'
       Desc = 'Delai avant repetition minimal et frequence maximale : edits et constructions plus reactifs.'
       Apply = {
           Set-Reg 'HKCU:\Control Panel\Keyboard' 'KeyboardDelay' '0' 'String'
           Set-Reg 'HKCU:\Control Panel\Keyboard' 'KeyboardSpeed' '31' 'String'
           Sync-InputFromRegistry
       } }
    @{ Tab = 'Input'; Recommended = $true; Name = 'Bloquer les popups Touches remanentes / filtres'
       Desc = 'Appuyer 5 fois sur Maj (ou maintenir Maj) en partie n''ouvrira plus de fenetre. Effet a la prochaine session Windows.'
       Apply = {
           Set-Reg 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags' '506' 'String'
           Set-Reg 'HKCU:\Control Panel\Accessibility\Keyboard Response' 'Flags' '122' 'String'
           Set-Reg 'HKCU:\Control Panel\Accessibility\ToggleKeys' 'Flags' '58' 'String'
       } }
    @{ Tab = 'Input'; Recommended = $true; Name = 'Ports USB : pas de mise en veille selective'
       Desc = 'Windows ne met plus en veille les ports USB : evite les micro-decrochages souris/clavier/casque.'
       Apply = {
           $sub = '2a737441-1930-4402-8d77-b2bebba308a3'; $set = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
           $scheme = Get-ActiveSchemeGuid
           if ($scheme -ne $script:State.Extras.UltimateGuid) {
               $q = powercfg /query $scheme $sub $set | Out-String
               $vals = [regex]::Matches($q, '0x([0-9a-fA-F]{8})') | ForEach-Object { [Convert]::ToInt32($_.Groups[1].Value, 16) }
               if (@($vals).Count -ge 2) { Remember-Extra 'UsbSuspend' @{ Scheme = $scheme; AC = @($vals)[-2]; DC = @($vals)[-1] } }
           }
           powercfg /setacvalueindex $scheme $sub $set 0 | Out-Null
           powercfg /setdcvalueindex $scheme $sub $set 0 | Out-Null
           powercfg /setactive $scheme | Out-Null
       } }

    # ----------------------------- FORTNITE -----------------------------
    @{ Tab = 'Fortnite'; Recommended = $true; Name = 'Fortnite en priorite CPU haute (permanente)'
       Desc = 'Windows lance automatiquement Fortnite en priorite "Haute" a chaque partie. Reglage Windows standard, aucun fichier du jeu n''est modifie.'
       Apply = {
           Set-Reg "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\$($script:FnExeName)\PerfOptions" 'CpuPriorityClass' 3
           $proc = Get-Process -Name 'FortniteClient-Win64-Shipping' -ErrorAction SilentlyContinue
           if ($proc) { $proc | ForEach-Object { $_.PriorityClass = 'High' } }
       } }
    @{ Tab = 'Fortnite'; Recommended = $true; Name = 'Fortnite sur le GPU haute performance'
       Desc = 'Force la carte graphique dediee (indispensable sur PC portable, sans effet negatif sur PC fixe).'
       Apply = {
           $exe = Require-FortniteExe
           Set-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' $exe 'GpuPreference=2;' 'String'
       } }
    @{ Tab = 'Fortnite'; Recommended = $false; Name = 'Desactiver les optimisations plein ecran'
       Desc = 'Peut reduire l''input lag en mode Plein ecran (DirectX 11). Inutile en DirectX 12 / Performance.'
       Apply = {
           $exe = Require-FortniteExe
           Set-Reg 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers' $exe '~ DISABLEDXMAXIMIZEDWINDOWEDMODE' 'String'
       } }
)

# ---------------------------------------------------------------------------
#  Interface
# ---------------------------------------------------------------------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="ZeroLag - Optimiseur Fortnite PC" Width="1000" Height="760" MinWidth="880" MinHeight="620"
        WindowStartupLocation="CenterScreen" Background="#0D0F14" Foreground="#E8ECF2"
        FontFamily="Segoe UI" FontSize="13">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Background" Value="#2F7BFF"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="16,9"/>
      <Setter Property="Margin" Value="0,0,10,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="9" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Ghost" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="#222834"/>
    </Style>
    <Style x:Key="Danger" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="#C2410C"/>
    </Style>
    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="#E8ECF2"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="b" Background="Transparent" CornerRadius="9" Padding="15,8" Margin="0,0,6,0">
              <ContentPresenter ContentSource="Header"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="#1B2029"/></Trigger>
              <Trigger Property="IsSelected" Value="True"><Setter TargetName="b" Property="Background" Value="#2F7BFF"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#151922"/>
      <Setter Property="Foreground" Value="#E8ECF2"/>
      <Setter Property="BorderBrush" Value="#2A3140"/>
      <Setter Property="CaretBrush" Value="#E8ECF2"/>
      <Setter Property="Padding" Value="6,4"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="#E8ECF2"/>
      <Setter Property="Margin" Value="0,0,0,10"/>
      <Setter Property="Cursor" Value="Hand"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="#141821"/>
      <Setter Property="BorderBrush" Value="#232A37"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="12"/>
      <Setter Property="Padding" Value="16"/>
      <Setter Property="Margin" Value="0,0,0,12"/>
    </Style>
    <Style x:Key="H" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="Margin" Value="0,0,0,8"/>
    </Style>
    <Style x:Key="Muted" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#8C96A8"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
  </Window.Resources>

  <Grid Margin="18">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="150"/>
    </Grid.RowDefinitions>

    <StackPanel Grid.Row="0" Orientation="Horizontal" Margin="0,0,0,14">
      <Border Width="42" Height="42" CornerRadius="11" Margin="0,0,12,0">
        <Border.Background>
          <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
            <GradientStop Color="#2F7BFF" Offset="0"/><GradientStop Color="#00D1B2" Offset="1"/>
          </LinearGradientBrush>
        </Border.Background>
        <TextBlock Text="0" FontSize="24" FontWeight="Black" Foreground="White" HorizontalAlignment="Center" VerticalAlignment="Center"/>
      </Border>
      <StackPanel VerticalAlignment="Center">
        <TextBlock Text="ZeroLag" FontSize="22" FontWeight="Black"/>
        <TextBlock Text="Reseau, latence, souris et clavier pour Fortnite - tout est reversible" Style="{StaticResource Muted}"/>
      </StackPanel>
    </StackPanel>

    <TabControl x:Name="Tabs" Grid.Row="1" Background="Transparent" BorderThickness="0" Padding="0,12,0,0">

      <TabItem Header="Tableau de bord">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel>
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="12"/><ColumnDefinition/></Grid.ColumnDefinitions>
              <Border Style="{StaticResource Card}" Grid.Column="0">
                <StackPanel><TextBlock Text="Ton PC" Style="{StaticResource H}"/><TextBlock x:Name="SysInfo" TextWrapping="Wrap" LineHeight="20"/></StackPanel>
              </Border>
              <Border Style="{StaticResource Card}" Grid.Column="2">
                <StackPanel><TextBlock Text="Connexion" Style="{StaticResource H}"/><TextBlock x:Name="NetInfo" TextWrapping="Wrap" LineHeight="20"/></StackPanel>
              </Border>
            </Grid>
            <Border Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock Text="Optimisation en 1 clic" Style="{StaticResource H}"/>
                <TextBlock Style="{StaticResource Muted}" Margin="0,0,0,12"
                  Text="Applique toutes les optimisations marquees (recommande) dans les onglets. Chaque valeur d'origine est sauvegardee pour pouvoir tout annuler."/>
                <CheckBox x:Name="ChkRestorePoint" IsChecked="True" Content="Creer d'abord un point de restauration Windows (conseille, ~30 s)"/>
                <CheckBox x:Name="ChkFnGraphics" IsChecked="True" Content="Optimiser aussi les graphismes de Fortnite (preset choisi dans l'onglet Fortnite, Competitif par defaut)"/>
                <StackPanel Orientation="Horizontal">
                  <Button x:Name="BtnOneClick" Content="Optimiser maintenant" FontSize="15" Padding="22,11"/>
                  <Button x:Name="BtnPing" Content="Tester mon ping Fortnite" Style="{StaticResource Ghost}"/>
                </StackPanel>
              </StackPanel>
            </Border>
            <Border Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock Text="Ping vers les serveurs Fortnite" Style="{StaticResource H}"/>
                <TextBlock x:Name="PingResults" FontFamily="Consolas" FontSize="13" TextWrapping="Wrap"
                           Text="Clique sur &quot;Tester mon ping Fortnite&quot; (jeu ferme, telechargements arretes)."/>
              </StackPanel>
            </Border>
          </StackPanel>
        </ScrollViewer>
      </TabItem>

      <TabItem Header="Reseau">
        <DockPanel>
          <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,10,0,0">
            <Button x:Name="BtnApplyNetwork" Content="Appliquer la selection"/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel>
              <Border Style="{StaticResource Card}">
                <TextBlock Style="{StaticResource Muted}" Text="Aucun logiciel ne peut raccourcir la distance jusqu'au serveur. Ce qui compte vraiment : jouer en cable Ethernet, choisir la bonne region de matchmaking, couper les telechargements. Ces reglages retirent les freins cote Windows (bridage, mises en veille, priorites)."/>
              </Border>
              <StackPanel x:Name="PanelNetwork"/>
            </StackPanel>
          </ScrollViewer>
        </DockPanel>
      </TabItem>

      <TabItem Header="Systeme et latence">
        <DockPanel>
          <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,10,0,0">
            <Button x:Name="BtnApplySystem" Content="Appliquer la selection"/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel x:Name="PanelSystem"/></ScrollViewer>
        </DockPanel>
      </TabItem>

      <TabItem Header="Souris et clavier">
        <DockPanel>
          <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,10,0,0">
            <Button x:Name="BtnApplyInput" Content="Appliquer la selection"/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel>
              <StackPanel x:Name="PanelInput"/>
              <Border Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock Text="Calculateur de sensibilite" Style="{StaticResource H}"/>
                  <StackPanel Orientation="Horizontal" Margin="0,0,0,10">
                    <TextBlock Text="DPI souris" VerticalAlignment="Center" Margin="0,0,8,0"/>
                    <TextBox x:Name="TxtDpi" Width="80" Text="800"/>
                    <TextBlock Text="Sensibilite X Fortnite (%)" VerticalAlignment="Center" Margin="20,0,8,0"/>
                    <TextBox x:Name="TxtSens" Width="80" Text="6.5"/>
                  </StackPanel>
                  <TextBlock x:Name="CalcResult" FontSize="15" FontWeight="SemiBold" Margin="0,0,0,8"/>
                  <TextBlock Style="{StaticResource Muted}" Text="Reperes : la plupart des joueurs PC competitifs sont entre 30 et 60 cm/360 (eDPI 40 a 65). Souris a 1000 Hz minimum, DPI entre 400 et 1600, et garde la meme sensibilite X et Y. Fortnite lit la souris en brut : l'acceleration Windows ne touche que les menus, mais la couper garde le meme ressenti partout."/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock Text="Clavier SteelSeries Apex Pro Mini" Style="{StaticResource H}"/>
                  <TextBlock x:Name="ApexStatus" TextWrapping="Wrap" LineHeight="20" Margin="0,0,0,10"/>
                  <StackPanel Orientation="Horizontal" Margin="0,0,0,14">
                    <Button x:Name="BtnOpenGG" Content="Ouvrir SteelSeries GG"/>
                    <Button x:Name="BtnApexCheck" Content="Detecter a nouveau" Style="{StaticResource Ghost}"/>
                  </StackPanel>
                  <TextBlock x:Name="ApexGuide" TextWrapping="Wrap" LineHeight="21"/>
                </StackPanel>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </DockPanel>
      </TabItem>

      <TabItem Header="Fortnite">
        <DockPanel>
          <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,10,0,0">
            <Button x:Name="BtnApplyFortnite" Content="Appliquer la selection"/>
          </StackPanel>
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel>
              <Border Style="{StaticResource Card}">
                <TextBlock x:Name="FnPath" TextWrapping="Wrap" Style="{StaticResource Muted}"/>
              </Border>
              <StackPanel x:Name="PanelFortnite"/>
              <Border Style="{StaticResource Card}">
                <StackPanel>
                  <TextBlock Text="Optimiser les graphismes de Fortnite" Style="{StaticResource H}"/>
                  <TextBlock Style="{StaticResource Muted}" Margin="0,0,0,12"
                    Text="Ecrit directement les reglages dans la config du jeu (GameUserSettings.ini). Fortnite doit etre ferme. L'original est sauvegarde et restaurable."/>
                  <RadioButton x:Name="RbCompet" GroupName="Preset" IsChecked="True" Foreground="#E8ECF2" Margin="0,0,0,8">
                    <TextBlock TextWrapping="Wrap"><Run FontWeight="SemiBold" Text="Competitif - mode Performance (FPS maximum)"/><LineBreak/><Run Foreground="#8C96A8" Text="Le choix des joueurs pro : rendu leger, tout au minimum sauf la distance d'affichage, pas d'herbe ni de flou. Ideal pour builder/editer et pour les PC moyens ou portables."/></TextBlock>
                  </RadioButton>
                  <RadioButton x:Name="RbBalanced" GroupName="Preset" Foreground="#E8ECF2" Margin="0,0,0,8">
                    <TextBlock TextWrapping="Wrap"><Run FontWeight="SemiBold" Text="Equilibre - DirectX 12 (bon PC)"/><LineBreak/><Run Foreground="#8C96A8" Text="Image plus propre, ombres et Lumen coupes pour garder des FPS eleves et stables. Pour carte graphique recente (RTX 2060 / RX 6600 ou mieux)."/></TextBlock>
                  </RadioButton>
                  <RadioButton x:Name="RbFpsOnly" GroupName="Preset" Foreground="#E8ECF2" Margin="0,0,0,12">
                    <TextBlock TextWrapping="Wrap"><Run FontWeight="SemiBold" Text="Juste la limite FPS"/><LineBreak/><Run Foreground="#8C96A8" Text="Ne touche pas a tes graphismes : seulement limite d'images, V-Sync et flou de mouvement desactives."/></TextBlock>
                  </RadioButton>
                  <StackPanel Orientation="Horizontal" Margin="0,0,0,12">
                    <TextBlock Text="Limite FPS" VerticalAlignment="Center" Margin="0,0,8,0"/>
                    <TextBox x:Name="TxtFps" Width="80" Text="240"/>
                    <TextBlock x:Name="HzHint" VerticalAlignment="Center" Margin="12,0,0,0" Style="{StaticResource Muted}"/>
                  </StackPanel>
                  <StackPanel Orientation="Horizontal">
                    <Button x:Name="BtnApplyIni" Content="Optimiser Fortnite"/>
                    <Button x:Name="BtnOpenIni" Content="Ouvrir le dossier" Style="{StaticResource Ghost}"/>
                  </StackPanel>
                  <TextBlock Style="{StaticResource Muted}" Margin="0,12,0,0"
                    Text="A verifier une fois dans le jeu : Mode fenetre = Plein ecran, resolution = celle de ton ecran, NVIDIA Reflex Low Latency = Active + Boost (cartes NVIDIA), region de matchmaking = la meilleure du test de ping. La limite FPS conseillee est indiquee a cote de la case (frequence de ton ecran)."/>
                </StackPanel>
              </Border>
            </StackPanel>
          </ScrollViewer>
        </DockPanel>
      </TabItem>

      <TabItem Header="Restauration">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel>
            <Border Style="{StaticResource Card}">
              <StackPanel>
                <TextBlock Text="Annuler les modifications" Style="{StaticResource H}"/>
                <TextBlock Style="{StaticResource Muted}" Margin="0,0,0,12"
                  Text="ZeroLag a garde la valeur d'origine de chaque reglage qu'il a modifie. Le bouton ci-dessous remet tout comme avant (registre, plan d'alimentation, DNS, QoS, carte reseau, config Fortnite)."/>
                <TextBlock x:Name="BackupInfo" Margin="0,0,0,12"/>
                <StackPanel Orientation="Horizontal">
                  <Button x:Name="BtnRestore" Content="Tout restaurer" Style="{StaticResource Danger}"/>
                  <Button x:Name="BtnRestorePoint" Content="Creer un point de restauration" Style="{StaticResource Ghost}"/>
                  <Button x:Name="BtnOpenData" Content="Ouvrir le dossier de sauvegarde" Style="{StaticResource Ghost}"/>
                </StackPanel>
              </StackPanel>
            </Border>
          </StackPanel>
        </ScrollViewer>
      </TabItem>
    </TabControl>

    <TextBox x:Name="LogBox" Grid.Row="2" Margin="0,12,0,0" IsReadOnly="True" FontFamily="Consolas" FontSize="12"
             VerticalScrollBarVisibility="Auto" TextWrapping="Wrap" Background="#0A0C10"/>
  </Grid>
</Window>
'@

$script:Window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($n in $xaml.SelectNodes('//*[@*[local-name()="Name"]]')) {
    $name = $n.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
    if ($name) { $ui[$name] = $script:Window.FindName($name) }
}
$script:LogBox = $ui.LogBox

function Update-UI {
    $script:Window.Dispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::Background)
}

function Write-Log([string]$Message) {
    $script:LogBox.AppendText(('[{0}] {1}' -f (Get-Date).ToString('HH:mm:ss'), $Message) + "`r`n")
    $script:LogBox.ScrollToEnd()
    Update-UI
}

function Set-Busy([bool]$Busy) {
    $ui.Tabs.IsEnabled = -not $Busy
    if ($Busy) { $script:Window.Cursor = [System.Windows.Input.Cursors]::Wait } else { $script:Window.Cursor = $null }
    Update-UI
}

function Update-BackupInfo {
    $n = $script:State.Registry.Count + $script:State.Extras.Count
    if ($n -eq 0) { $ui.BackupInfo.Text = 'Aucune modification enregistree pour le moment.' }
    else { $ui.BackupInfo.Text = "$n element(s) sauvegarde(s) et restaurable(s)." }
}

# Cases a cocher generees depuis le catalogue
$brushMuted = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(0x8C, 0x96, 0xA8))
$brushTag   = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromRgb(0x00, 0xD1, 0xB2))
foreach ($t in $script:Tweaks) {
    $panel = $ui["Panel$($t.Tab)"]
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $script:Window.FindResource('Card')
    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.IsChecked = $t.Recommended
    $cb.Margin = '0'
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = '6,-2,0,0'
    $title = New-Object System.Windows.Controls.TextBlock
    $title.FontWeight = 'SemiBold'; $title.FontSize = 14
    $title.Inlines.Add((New-Object System.Windows.Documents.Run $t.Name))
    if ($t.Recommended) {
        $tag = New-Object System.Windows.Documents.Run '   recommande'
        $tag.Foreground = $brushTag; $tag.FontSize = 11
        $title.Inlines.Add($tag)
    }
    if ($t.Restart) {
        $tag2 = New-Object System.Windows.Documents.Run '   redemarrage'
        $tag2.Foreground = [System.Windows.Media.Brushes]::Orange; $tag2.FontSize = 11
        $title.Inlines.Add($tag2)
    }
    $desc = New-Object System.Windows.Controls.TextBlock
    $desc.Text = $t.Desc; $desc.TextWrapping = 'Wrap'; $desc.Foreground = $brushMuted; $desc.Margin = '0,3,0,0'
    [void]$sp.Children.Add($title); [void]$sp.Children.Add($desc)
    $cb.Content = $sp
    $card.Child = $cb
    [void]$panel.Children.Add($card)
    $t.CheckBox = $cb
}

# ---------------------------------------------------------------------------
#  Actions
# ---------------------------------------------------------------------------
function Invoke-Tweaks($List) {
    $List = @($List)
    if ($List.Count -eq 0) { Write-Log 'Rien de coche.'; return }
    Set-Busy $true
    $ok = 0; $restart = $false
    foreach ($t in $List) {
        Write-Log "-> $($t.Name)"
        try {
            & $t.Apply
            $ok++
            if ($t.Restart) { $restart = $true }
            Write-Log '   OK'
        } catch {
            Write-Log "   ECHEC : $($_.Exception.Message)"
        }
        Save-State
    }
    Write-Log "Termine : $ok/$($List.Count) optimisation(s) appliquee(s)."
    if ($restart) { Write-Log 'Un redemarrage du PC est necessaire pour certains reglages.' }
    Update-BackupInfo
    Refresh-Info
    Set-Busy $false
}

function New-RestorePoint {
    Write-Log 'Creation du point de restauration (peut prendre 30 s)...'
    try {
        Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue
        Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'SystemRestorePointCreationFrequency' 0
        Checkpoint-Computer -Description 'Avant ZeroLag' -RestorePointType 'MODIFY_SETTINGS'
        Save-State
        Write-Log '   Point de restauration cree.'
    } catch {
        Write-Log "   Impossible de creer le point de restauration : $($_.Exception.Message)"
    }
}

function Restore-All {
    $r = [System.Windows.MessageBox]::Show('Remettre tous les reglages modifies par ZeroLag a leur valeur d''origine ?', $script:AppName, 'YesNo', 'Question')
    if ($r -ne 'Yes') { return }
    Set-Busy $true
    $x = $script:State.Extras
    $errors = 0

    foreach ($e in @($script:State.Registry.Values)) {
        try { Restore-RegEntry $e } catch { $errors++; Write-Log "   Registre $($e.Name) : $($_.Exception.Message)" }
    }
    Write-Log "Registre : $($script:State.Registry.Count) valeur(s) restauree(s)."
    try { Sync-InputFromRegistry } catch { }

    if ($x.UsbSuspend) {
        try {
            $s = $x.UsbSuspend
            powercfg /setacvalueindex $s.Scheme 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 $s.AC | Out-Null
            powercfg /setdcvalueindex $s.Scheme 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 $s.DC | Out-Null
        } catch { $errors++ }
    }
    if ($x.PowerScheme) {
        powercfg /setactive $x.PowerScheme | Out-Null
        Write-Log 'Plan d''alimentation d''origine reactive.'
    }
    if ($x.UltimateGuid -and $x.UltimateGuid -ne (Get-ActiveSchemeGuid)) { cmd /c "powercfg /delete $($x.UltimateGuid) 2>&1" | Out-Null }

    if ($x.Qos) {
        Get-NetQosPolicy -Name 'ZeroLag-Fortnite' -ErrorAction SilentlyContinue | Remove-NetQosPolicy -Confirm:$false
        Write-Log 'Regle QoS supprimee.'
    }
    if ($x.Dns) {
        foreach ($k in @($x.Dns.Keys)) {
            try {
                $d = $x.Dns[$k]
                if ($d.Static -and @($d.Servers).Count -gt 0) { Set-DnsClientServerAddress -InterfaceIndex ([int]$k) -ServerAddresses ([string[]]$d.Servers) }
                else { Set-DnsClientServerAddress -InterfaceIndex ([int]$k) -ResetServerAddresses }
            } catch { $errors++ }
        }
        ipconfig /flushdns | Out-Null
        Write-Log 'DNS d''origine remis.'
    }
    if ($x.NicPower) {
        foreach ($n in @($x.NicPower.Keys)) {
            try { Set-NetAdapterPowerManagement -Name $n -AllowComputerToTurnOffDevice $x.NicPower[$n] } catch { $errors++ }
        }
    }
    if ($x.NicEee) {
        foreach ($n in @($x.NicEee.Keys)) {
            try { Set-NetAdapterAdvancedProperty -Name $n -RegistryKeyword '*EEE' -RegistryValue $x.NicEee[$n] } catch { $errors++ }
        }
    }
    if ($x.Ini -and (Test-Path $script:IniBackup)) {
        if (Test-FortniteRunning) { Write-Log 'Fortnite est ouvert : config du jeu non restauree, ferme-le et recommence.'; $errors++ }
        else {
            Copy-Item -LiteralPath $script:IniBackup -Destination $script:FnIni -Force
            Remove-Item -LiteralPath $script:IniBackup -Force
            Write-Log 'Config Fortnite d''origine remise.'
        }
    }

    if ($errors -eq 0) {
        $script:State = @{ Registry = @{}; Extras = @{} }
        Save-State
        Write-Log 'Restauration terminee. Redemarre le PC pour tout remettre a zero proprement.'
    } else {
        Save-State
        Write-Log "Restauration terminee avec $errors avertissement(s). La sauvegarde est conservee."
    }
    Update-BackupInfo
    Refresh-Info
    Set-Busy $false
}

function Start-PingTest {
    Set-Busy $true
    $servers = [ordered]@{
        'Europe'          = 'ping-eu.ds.on.epicgames.com'
        'NA-Est'          = 'ping-nae.ds.on.epicgames.com'
        'NA-Centre'       = 'ping-nac.ds.on.epicgames.com'
        'NA-Ouest'        = 'ping-naw.ds.on.epicgames.com'
        'Bresil'          = 'ping-br.ds.on.epicgames.com'
        'Oceanie'         = 'ping-oce.ds.on.epicgames.com'
        'Asie'            = 'ping-asia.ds.on.epicgames.com'
        'Moyen-Orient'    = 'ping-me.ds.on.epicgames.com'
    }
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add(('{0,-16}{1,8}{2,8}{3,9}{4,8}' -f 'Cible', 'Moy.', 'Min', 'Gigue', 'Perte'))
    $ui.PingResults.Text = ($lines -join "`n") + "`nMesure en cours..."
    Update-UI

    $gw = (Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1).NextHop
    $targets = [ordered]@{}
    if ($gw) { $targets['Ta box (local)'] = $gw }
    foreach ($k in $servers.Keys) { $targets[$k] = $servers[$k] }

    $best = $null; $local = $null
    foreach ($name in $targets.Keys) {
        $r = Measure-Ping $targets[$name]
        if ($r) {
            $lines.Add(('{0,-16}{1,6} ms{2,5} ms{3,6} ms{4,7}%' -f $name, $r.Avg, $r.Min, $r.Jitter, $r.Loss))
            if ($name -eq 'Ta box (local)') { $local = $r }
            elseif (-not $best -or $r.Avg -lt $best.Avg) { $best = [pscustomobject]@{ Name = $name; Avg = $r.Avg; Jitter = $r.Jitter; Loss = $r.Loss } }
        } else {
            $lines.Add(('{0,-16}{1,8}' -f $name, 'injoignable'))
        }
        $ui.PingResults.Text = ($lines -join "`n") + "`nMesure en cours..."
        Update-UI
    }
    $lines.Add('')
    if ($best) {
        if ($best.Avg -lt 30) { $q = 'excellent' } elseif ($best.Avg -lt 60) { $q = 'bon' } elseif ($best.Avg -lt 100) { $q = 'moyen' } else { $q = 'eleve' }
        $lines.Add("Meilleure region : $($best.Name) ($($best.Avg) ms, $q). Dans Fortnite : Reglages > Jeu > Region de matchmaking.")
        if ($best.Jitter -gt 8) { $lines.Add('Gigue elevee : ta connexion est instable (Wi-Fi, appareils qui telechargent, box saturee).') }
        if ($best.Loss -gt 0) { $lines.Add('Paquets perdus : verifie le cable/Wi-Fi et redemarre la box.') }
    } else {
        $lines.Add('Aucun serveur n''a repondu (pare-feu, VPN ou connexion coupee).')
    }
    if ($local -and ($local.Avg -gt 5 -or $local.Jitter -gt 3)) {
        $lines.Add("Ping vers ta box anormal ($($local.Avg) ms) : le probleme vient de ton reseau local, passe en Ethernet si possible.")
    }
    $ui.PingResults.Text = $lines -join "`n"
    Write-Log 'Test de ping termine.'
    Set-Busy $false
}

function Remove-IniValue($Lines, [string]$Section, [string]$Key) {
    $header = "[$Section]"; $in = $false
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $t = $Lines[$i].Trim()
        if ($t.StartsWith('[')) { $in = ($t -eq $header); continue }
        if ($in -and $Lines[$i] -match ('^\s*' + [regex]::Escape($Key) + '\s*=')) { $Lines.RemoveAt($i); $i-- }
    }
}

function Get-FortnitePreset([string]$Name) {
    # Echelle Unreal : 0 = Bas, 1 = Moyen, 2 = Eleve, 3 = Epique
    switch ($Name) {
        'Compet' {
            return @{
                Label = 'Competitif (mode Performance)'
                Rhi = 'dx11'; FeatureLevel = 'es31'
                Bools = @{ bShowGrass = 'False'; bRayTracing = 'False' }
                Scal = @{ ResolutionQuality = '100.000000'; ViewDistanceQuality = 2; AntiAliasingQuality = 0; ShadowQuality = 0
                          GlobalIlluminationQuality = 0; ReflectionQuality = 0; PostProcessQuality = 0; TextureQuality = 0
                          EffectsQuality = 0; FoliageQuality = 0; ShadingQuality = 0 }
            }
        }
        'Balanced' {
            return @{
                Label = 'Equilibre (DirectX 12)'
                Rhi = 'dx12'; FeatureLevel = $null
                Bools = @{ bShowGrass = 'False'; bRayTracing = 'False' }
                Scal = @{ ResolutionQuality = '100.000000'; ViewDistanceQuality = 3; AntiAliasingQuality = 1; ShadowQuality = 0
                          GlobalIlluminationQuality = 0; ReflectionQuality = 0; PostProcessQuality = 0; TextureQuality = 2
                          EffectsQuality = 1; FoliageQuality = 0; ShadingQuality = 1 }
            }
        }
    }
    return $null
}

function Apply-FortniteIni {
    if (Test-FortniteRunning) { [System.Windows.MessageBox]::Show('Ferme Fortnite avant de l''optimiser.', $script:AppName) | Out-Null; return }
    if (-not (Test-Path -LiteralPath $script:FnIni)) { Write-Log "Config Fortnite introuvable ($($script:FnIni)). Lance le jeu une fois, quitte-le, puis recommence."; return }
    $fps = 0
    if (-not [int]::TryParse($ui.TxtFps.Text.Trim(), [ref]$fps) -or $fps -lt 0 -or $fps -gt 1000) { Write-Log 'Limite FPS invalide (0 a 1000, 0 = illimite).'; return }
    if ($ui.RbCompet.IsChecked) { $preset = Get-FortnitePreset 'Compet' }
    elseif ($ui.RbBalanced.IsChecked) { $preset = Get-FortnitePreset 'Balanced' }
    else { $preset = $null }

    Set-Busy $true
    try {
        if (-not (Test-Path -LiteralPath $script:IniBackup)) { Copy-Item -LiteralPath $script:FnIni -Destination $script:IniBackup -Force }
        $script:State.Extras['Ini'] = $true
        Save-State
        $f = Read-TextFilePreserve $script:FnIni
        $sec = '/Script/FortniteGame.FortGameUserSettings'
        Set-IniValue $f.Lines $sec 'FrameRateLimit' ('{0}.000000' -f $fps)
        Set-IniValue $f.Lines $sec 'bUseVSync' 'False'
        Set-IniValue $f.Lines $sec 'bMotionBlur' 'False'
        Set-IniValue $f.Lines $sec 'bDisableMouseAcceleration' 'True'
        $txt = "limite $fps FPS, V-Sync et flou de mouvement coupes"
        if ($preset) {
            foreach ($k in $preset.Bools.Keys) { Set-IniValue $f.Lines $sec $k $preset.Bools[$k] }
            foreach ($k in $preset.Scal.Keys)  { Set-IniValue $f.Lines 'ScalabilityGroups' "sg.$k" ([string]$preset.Scal[$k]) }
            Set-IniValue $f.Lines 'D3DRHIPreference' 'PreferredRHI' $preset.Rhi
            if ($preset.FeatureLevel) { Set-IniValue $f.Lines 'D3DRHIPreference' 'PreferredFeatureLevel' $preset.FeatureLevel }
            else { Remove-IniValue $f.Lines 'D3DRHIPreference' 'PreferredFeatureLevel' }
            $txt = "preset $($preset.Label), $txt"
        }
        [IO.File]::WriteAllText($script:FnIni, ($f.Lines -join "`r`n"), $f.Encoding)
        Write-Log "Fortnite optimise : $txt."
        Write-Log 'Lance le jeu : le premier chargement peut etre un peu plus long (compilation des shaders), c''est normal.'
        Update-BackupInfo
    } catch {
        Write-Log "Echec de l'ecriture de la config : $($_.Exception.Message)"
    }
    Set-Busy $false
}

function Update-Calc {
    $dpi = 0.0; $sens = 0.0
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $okD = [double]::TryParse($ui.TxtDpi.Text.Replace(',', '.'), [Globalization.NumberStyles]::Float, $inv, [ref]$dpi)
    $okS = [double]::TryParse($ui.TxtSens.Text.Replace(',', '.'), [Globalization.NumberStyles]::Float, $inv, [ref]$sens)
    if (-not $okD -or -not $okS -or $dpi -le 0 -or $sens -le 0) { $ui.CalcResult.Text = 'Entre un DPI et une sensibilite valides.'; return }
    # Fortnite : environ 0,005555 degre par count et par % de sensibilite
    $degPerCount = $sens * 0.005555
    $cm360 = 360 / $degPerCount / $dpi * 2.54
    $edpi = $dpi * $sens / 100
    $ui.CalcResult.Text = ('eDPI : {0:N1}      ~ {1:N1} cm pour un tour complet (360 degres)' -f $edpi, $cm360)
}

function Refresh-Info {
    try {
        $os  = Get-CimInstance Win32_OperatingSystem
        $cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
        $gpus = @(Get-CimInstance Win32_VideoController | Where-Object { $_.Name -notmatch 'Basic|Virtual|Remote' })
        $ram = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
        $plan = ((powercfg /getactivescheme | Out-String) -replace '.*\(', '' -replace '\).*', '').Trim()
        $hz = ($gpus | Where-Object { $_.CurrentRefreshRate } | Select-Object -First 1).CurrentRefreshRate
        $txt = "Windows : $($os.Caption)`nProcesseur : $cpu`nCarte graphique : $(($gpus | ForEach-Object Name) -join ', ')`nMemoire : $ram Go`nPlan d'alimentation : $plan"
        if ($hz) { $txt += "`nEcran : $hz Hz"; $ui.HzHint.Text = "Ton ecran : $hz Hz - conseille : $hz ou un peu plus"; if (-not $script:FpsSet) { $ui.TxtFps.Text = [string]([math]::Max([int]$hz, 60)); $script:FpsSet = $true } }
        $ui.SysInfo.Text = $txt
    } catch { $ui.SysInfo.Text = 'Infos systeme indisponibles.' }

    try {
        $ads = Get-ActiveAdapters
        if ($ads.Count -eq 0) { $ui.NetInfo.Text = 'Aucune carte reseau connectee.' }
        else {
            $parts = foreach ($a in $ads) {
                $kind = if (Test-IsWifi $a) { 'Wi-Fi' } else { 'Ethernet (cable)' }
                "$kind - $($a.InterfaceDescription)`nDebit du lien : $($a.LinkSpeed)"
            }
            $t = $parts -join "`n`n"
            if (@($ads | Where-Object { Test-IsWifi $_ }).Count -gt 0 -and @($ads | Where-Object { -not (Test-IsWifi $_) }).Count -eq 0) {
                $t += "`n`nTu joues en Wi-Fi : un cable Ethernet est LE meilleur gain possible (ping stable, zero perte)."
            }
            $ui.NetInfo.Text = $t
        }
    } catch { $ui.NetInfo.Text = 'Infos reseau indisponibles.' }

    $exe = Get-FortniteExe
    if ($exe) { $ui.FnPath.Text = "Fortnite detecte : $exe" }
    else { $ui.FnPath.Text = 'Fortnite non detecte (installation Epic Games introuvable). Les reglages lies a l''executable seront ignores.' }
}

function Get-GGExe {
    $paths = @(
        (Join-Path $env:ProgramFiles 'SteelSeries\GG\SteelSeriesGG.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'SteelSeries\GG\SteelSeriesGG.exe'),
        (Join-Path $env:ProgramFiles 'SteelSeries\SteelSeries Engine 3\SteelSeriesEngine3.exe')
    )
    foreach ($p in $paths) { if ($p -and (Test-Path -LiteralPath $p)) { return $p } }
    return $null
}

function Update-ApexStatus {
    $devs = @(Get-CimInstance Win32_PnPEntity -Filter "DeviceID LIKE '%VID_1038%'" -ErrorAction SilentlyContinue)
    $apex = $devs | Where-Object { $_.Name -match 'Apex' } | Select-Object -First 1
    $kb   = $devs | Where-Object { $_.PNPClass -eq 'Keyboard' } | Select-Object -First 1
    if ($apex)   { $t = "Clavier detecte : $($apex.Name)" }
    elseif ($kb) { $t = 'Clavier SteelSeries detecte.' }
    else         { $t = 'Aucun clavier SteelSeries detecte. Branche-le en USB directement sur le PC (pas via un hub), puis clique sur "Detecter a nouveau".' }
    $gg = Get-GGExe
    if ($gg) { $t += "`nSteelSeries GG est installe." ; $ui.BtnOpenGG.Content = 'Ouvrir SteelSeries GG' }
    else     { $t += "`nSteelSeries GG n'est pas installe : il est indispensable pour regler l'Apex Pro Mini."; $ui.BtnOpenGG.Content = 'Telecharger SteelSeries GG' }
    $ui.ApexStatus.Text = $t
}

function Open-GG {
    $gg = Get-GGExe
    if ($gg) { Start-Process -FilePath $gg; Write-Log 'SteelSeries GG ouvert : va dans Engine > Apex Pro Mini.' }
    else { Start-Process 'https://steelseries.com/gg'; Write-Log 'Page de telechargement de SteelSeries GG ouverte.' }
}

$script:ApexGuideText = @"
Reglages conseilles dans SteelSeries GG > Engine > Apex Pro Mini :

1. Actionnement (OmniPoint) - touche par touche
   - Deplacements (ZQSD en AZERTY / WASD en QWERTY) : 1.0 a 1.5 mm, pour ne pas bouger par erreur.
   - Construction, edition, armes : 0.6 a 1.0 mm, pour plus de reactivite.
   - Descends par petits pas : trop bas = fausses frappes quand tu poses les doigts.

2. Rapid Trigger / Rapid Tap (si ton modele ou ton firmware le propose)
   - A activer sur les touches de deplacement : arrets et changements de direction instantanes.
   - Mets d'abord le firmware a jour dans GG, sinon l'option peut ne pas apparaitre.

3. Mode jeu : bloque la touche Windows pour ne plus sortir de la partie par accident.

4. Profil : enregistre-le dans la memoire du clavier, il marche alors meme sans GG ouvert.

5. Clavier 60 % : pas de touches F ni de fleches, et la couche FN est lente en combat.
   Garde tes binds Fortnite sur les touches principales (ex. edit sur F ou G, pieges sur 5-6).

6. Branchement : port USB a l'arriere du PC (carte mere), cable d'origine, pas de hub.
   Les reglages "Repetition clavier" et "Ports USB : pas de mise en veille" ci-dessus completent le tout.
"@

function Run-Safe([scriptblock]$Body) {
    try { & $Body } catch { Write-Log "Erreur : $($_.Exception.Message)"; Set-Busy $false }
}

function Get-TweaksFor([string]$Tab) { $script:Tweaks | Where-Object { $_.Tab -eq $Tab -and $_.CheckBox.IsChecked } }

# ---------------------------------------------------------------------------
#  Evenements
# ---------------------------------------------------------------------------
$ui.BtnApplyNetwork.Add_Click({ Run-Safe { Invoke-Tweaks (Get-TweaksFor 'Network') } })
$ui.BtnApplySystem.Add_Click({ Run-Safe { Invoke-Tweaks (Get-TweaksFor 'System') } })
$ui.BtnApplyInput.Add_Click({ Run-Safe { Invoke-Tweaks (Get-TweaksFor 'Input') } })
$ui.BtnApplyFortnite.Add_Click({ Run-Safe { Invoke-Tweaks (Get-TweaksFor 'Fortnite') } })
$ui.BtnOneClick.Add_Click({ Run-Safe {
    if ($ui.ChkRestorePoint.IsChecked) { Set-Busy $true; New-RestorePoint; Set-Busy $false }
    Invoke-Tweaks ($script:Tweaks | Where-Object { $_.Recommended })
    if ($ui.ChkFnGraphics.IsChecked) { Apply-FortniteIni }
} })
$ui.BtnPing.Add_Click({ Run-Safe { Start-PingTest } })
$ui.BtnApplyIni.Add_Click({ Run-Safe { Apply-FortniteIni } })
$ui.BtnOpenIni.Add_Click({ Run-Safe {
    $dir = Split-Path $script:FnIni
    if (Test-Path $dir) { Start-Process explorer.exe $dir } else { Write-Log 'Dossier de config Fortnite introuvable.' }
} })
$ui.BtnRestore.Add_Click({ Run-Safe { Restore-All } })
$ui.BtnRestorePoint.Add_Click({ Run-Safe { Set-Busy $true; New-RestorePoint; Update-BackupInfo; Set-Busy $false } })
$ui.BtnOpenData.Add_Click({ Run-Safe { Start-Process explorer.exe $script:DataDir } })
$ui.BtnOpenGG.Add_Click({ Run-Safe { Open-GG } })
$ui.BtnApexCheck.Add_Click({ Run-Safe { Update-ApexStatus; Write-Log 'Detection du clavier terminee.' } })
$ui.TxtDpi.Add_TextChanged({ Run-Safe { Update-Calc } })
$ui.TxtSens.Add_TextChanged({ Run-Safe { Update-Calc } })

# ---------------------------------------------------------------------------
#  Demarrage
# ---------------------------------------------------------------------------
Load-State
$script:Window.Add_ContentRendered({
    Write-Log 'ZeroLag pret. Lance un test de ping, puis "Optimiser maintenant".'
    Refresh-Info
    Update-BackupInfo
    Update-Calc
    $ui.ApexGuide.Text = $script:ApexGuideText
    try { Update-ApexStatus } catch { $ui.ApexStatus.Text = 'Detection du clavier indisponible.' }
})
[void]$script:Window.ShowDialog()
