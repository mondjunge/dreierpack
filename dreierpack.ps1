# dreierpack - Apache + PHP, MariaDB and Mailpit (plus phpMyAdmin) for local
# development on Windows.
#
# One folder, no installer, no Windows services, no tray icon.
# Run "dp help" for the commands. Works with Windows PowerShell 5.1 and PowerShell 7.
#
# This file is plain ASCII on purpose: Windows PowerShell 5.1 misreads UTF-8
# scripts that have no byte order mark.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$Root = $PSScriptRoot
$UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) dreierpack'
$VcRedistUrl = 'https://aka.ms/vc14/vc_redist.x64.exe'

$Dir = @{}
foreach ($n in 'bin', 'data', 'etc', 'logs', 'tmp', 'cache', 'backups', 'templates') {
    $Dir[$n] = Join-Path $Root $n
}

# HTTPS: the certificate authority and the certificate it signs ("dp ssl").
$Ssl = @{ Dir = (Join-Path $Dir.data 'ssl') }
$sslFiles = @{ CaKey = 'ca.key'; CaCert = 'ca.crt'; Key = 'server.key'; Cert = 'server.crt'; Names = 'server.names' }
foreach ($n in $sslFiles.Keys) { $Ssl[$n] = Join-Path $Ssl.Dir $sslFiles[$n] }

# What gets downloaded. Marker = a file that identifies the program folder
# inside the archive; Service = the service that has to stop while it is swapped.
$Components = [ordered]@{
    apache  = @{ Marker = 'bin\httpd.exe';    Service = 'apache' }
    php     = @{ Marker = 'php.exe';          Service = 'apache' }
    mariadb = @{ Marker = 'bin\mariadbd.exe'; Service = 'mariadb' }
    mailpit = @{ Marker = 'mailpit.exe';      Service = 'mailpit' }
    phpmyadmin = @{ Marker = 'config.sample.inc.php'; Service = 'apache' }
}

$ServiceAlias = @{ web = 'apache'; httpd = 'apache'; php = 'apache'; db = 'mariadb'; mysql = 'mariadb'; mail = 'mailpit' }

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

function Step($text) {
    # In the live view there is one line for messages; everywhere else they scroll.
    if ($Dash.Active) { $Dash.Message = [string]$text; $Dash.MessageColor = 'dim'; return }
    Clear-Progress
    Write-Host "  $text"
}

function Warn($text) {
    if ($Dash.Active) { $Dash.Message = "! $text"; $Dash.MessageColor = 'warn'; return }
    Clear-Progress
    Write-Host "  ! $text" -ForegroundColor Yellow
}
function Quote($text) { '"' + $text + '"' }
function Slash($path) { $path -replace '\\', '/' }

function Write-Text($path, $text) {
    # UTF-8 without BOM - Apache and MariaDB choke on a BOM.
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
}

function Invoke-Native($exe, [string[]]$arguments) {
    # Runs a program and captures its output. Windows PowerShell 5.1 turns
    # stderr lines into terminating errors under 'Stop', hence the local override.
    $ErrorActionPreference = 'Continue'
    $out = & $exe @arguments 2>&1 | ForEach-Object { "$_" }
    @{ Code = $LASTEXITCODE; Output = ($out -join "`n") }
}

function Read-Config {
    $cfg = Import-PowerShellDataFile (Join-Path $Root 'config.psd1')
    $local = Join-Path $Root 'config.local.psd1'
    if (Test-Path $local) {
        $over = Import-PowerShellDataFile $local
        foreach ($key in $over.Keys) {
            if ($cfg[$key] -is [hashtable] -and $over[$key] -is [hashtable]) {
                foreach ($sub in $over[$key].Keys) { $cfg[$key][$sub] = $over[$key][$sub] }
            }
            else { $cfg[$key] = $over[$key] }
        }
    }
    $cfg
}

function Get-InstalledVersion($name) {
    $file = Join-Path $Dir.bin "$name\.version"
    if (Test-Path $file) { (Get-Content $file -Raw).Trim() }
}

function Get-Line($version) {
    # '11.8.10' -> '11.8'
    ($version -split '[.-]')[0..1] -join '.'
}

function Get-NeededComponents($services) {
    $list = @()
    foreach ($name in $Components.Keys) {
        if ($name -eq 'phpmyadmin' -and -not $Cfg.PhpMyAdmin) { continue }
        if ($services -contains $Components[$name].Service) { $list += $name }
    }
    $list
}

function Resolve-Services($names) {
    if (-not $names -or $names.Count -eq 0) { return @($Cfg.Services) }
    $picked = @()
    foreach ($name in $names) {
        $key = $name.ToLower()
        if ($ServiceAlias.ContainsKey($key)) { $key = $ServiceAlias[$key] }
        if (-not $ServiceDefs.Contains($key)) {
            throw "Unknown service '$name'. Use: $(@($ServiceDefs.Keys) -join ', ')."
        }
        $picked += $key
    }
    @($ServiceDefs.Keys | Where-Object { $picked -contains $_ })
}

# ---------------------------------------------------------------------------
# Terminal output
#
# In a terminal: colors, a status panel and an animated progress line.
# Redirected to a file or a pipe, or with NO_COLOR set: plain text.
# The characters are built from their code points, so this file stays ASCII;
# all of them exist in Consolas, the font of the classic Windows console.
# ---------------------------------------------------------------------------

$Esc = [char]27
$Fancy = $false
$PanelWidth = 64
$Interactive = $false
$Progress = @{ Shown = $false; Frame = 0; Lit = @{}; Stopped = @() }
# The live view ("dp" or "dp start" in a terminal). Lines: the screen being put together.
$Dash = @{ Active = $false; Lines = $null; Message = ''; MessageColor = 'dim'; Progress = ''; Log = '' }
$Glyph = @{
    Dot = [char]0x25CF; Ring = [char]0x25CB; Tile = [char]0x25A0
    LowerHalf = [char]0x2584; UpperHalf = [char]0x2580; Full = [char]0x2588
    H =[char]0x2500; V = [char]0x2502
    TopLeft = [char]0x256D; TopRight = [char]0x256E; BottomLeft = [char]0x2570; BottomRight = [char]0x256F
    Left = [char]0x251C; Right = [char]0x2524; Branch = [char]0x2514
    Arrow = [char]0x2192; Cross = [char]0xD7
}
# One color per service, as red;green;blue. 'text' is empty: the terminal's
# own text color, so it reads on dark and on light backgrounds.
$Palette = @{
    apache = '255;122;89'; mariadb = '77;184;255'; mailpit = '255;200;87'
    ok = '87;217;130'; bad = '255;99;99'; warn = '255;200;87'
    text = ''; dim = '125;133;150'; frame = '72;80;100'
}

function Test-Fancy {
    if ($env:NO_COLOR) { return $false }
    if ($env:FORCE_COLOR -and $env:FORCE_COLOR -ne '0') { return $true }
    try {
        if ([Console]::IsOutputRedirected -or -not $Host.UI.SupportsVirtualTerminal) { return $false }
        [Console]::WindowWidth -ge ($PanelWidth + 6)
    }
    catch { $false }
}

function Out-Line($text) {
    # The live view collects a whole screen and writes it in one go.
    if ($null -ne $Dash.Lines) { $Dash.Lines.Add([string]$text) }
    else { Write-Host $text }
}

function Paint($text, $color, $bold) {
    if (-not $Fancy) { return [string]$text }
    $codes = @()
    if ($bold) { $codes += '1' }
    if ($Palette[$color]) { $codes += '38;2;' + $Palette[$color] }
    if (-not $codes.Count) { return [string]$text }
    "$Esc[$($codes -join ';')m$text$Esc[0m"
}

function Paint-Gradient($text, $colors) {
    # Bold text that runs through the given colors from left to right.
    $stops = @($colors | ForEach-Object { , @($Palette[$_] -split ';' | ForEach-Object { [int]$_ }) })
    $out = ''
    for ($i = 0; $i -lt $text.Length; $i++) {
        $pos = $i / [math]::Max(1, $text.Length - 1) * ($stops.Count - 1)
        $from = [math]::Min([int][math]::Floor($pos), $stops.Count - 2)
        $part = $pos - $from
        $rgb = 0..2 | ForEach-Object { [int]($stops[$from][$_] + ($stops[$from + 1][$_] - $stops[$from][$_]) * $part) }
        $out += "$Esc[1;38;2;$($rgb -join ';')m$($text[$i])"
    }
    "$out$Esc[0m"
}

function Clear-Progress {
    if ($Progress.Shown) {
        Write-Host "`r$Esc[2K$Esc[?25h" -NoNewline
        $Progress.Shown = $false
    }
}

function Show-Progress($svc, $verb) {
    # One line that redraws itself: a tile per service, lit while it runs,
    # blinking while it starts or stops.
    if (-not $Fancy) { return }
    $Progress.Frame++
    $tiles = foreach ($name in $ServiceDefs.Keys) {
        $color = 'frame'
        if ($name -eq $svc) { if ($Progress.Frame % 2) { $color = $name } else { $color = 'dim' } }
        elseif ($Progress.Lit[$name]) { $color = $name }
        Paint $Glyph.Tile $color
    }
    $dots = '.' * (1 + $Progress.Frame % 3)
    $line = '  ' + ($tiles -join ' ') + '  ' + (Paint "$verb $svc" 'text') + (Paint $dots 'dim')
    if ($Dash.Active) {
        # The live view redraws itself, so the panel follows what happens.
        $Dash.Progress = $line
        Show-Dashboard
        return
    }
    Write-Host "`r$Esc[2K$Esc[?25l$line" -NoNewline
    $Progress.Shown = $true
}

function Format-Age($start) {
    $s = [int]((Get-Date) - $start).TotalSeconds
    if ($s -lt 60) { return "${s}s" }
    if ($s -lt 3600) { return '{0}m {1:00}s' -f [math]::Floor($s / 60), ($s % 60) }
    if ($s -lt 86400) { return '{0}h {1:00}m' -f [math]::Floor($s / 3600), [math]::Floor(($s % 3600) / 60) }
    '{0}d {1}h' -f [math]::Floor($s / 86400), [math]::Floor(($s % 86400) / 3600)
}

function Cell($text, $width, $color, $bold) {
    # A piece of a panel row. A negative width aligns to the right.
    if (-not $color) { $color = 'dim' }
    # [int]: Windows PowerShell 5.1 hands a bare -9 over as text.
    @{ Text = [string]$text; Width = [int]$width; Color = $color; Bold = $bold }
}

function Write-Row($cells) {
    $used = 0
    $line = ''
    foreach ($cell in @($cells)) {
        $text = $cell.Text
        if ($cell.Width -lt 0) { $text = $text.PadLeft(-$cell.Width) } else { $text = $text.PadRight($cell.Width) }
        $used += $text.Length
        $line += Paint $text $cell.Color $cell.Bold
    }
    $frame = Paint $Glyph.V 'frame'
    Out-Line ("  $frame " + $line + (' ' * [math]::Max(0, $PanelWidth - $used)) + " $frame")
}

function Write-Rule($left, $right, $title) {
    if ($title) {
        $rest = ' ' + ([string]$Glyph.H * ($PanelWidth - $title.Length - 1)) + $right
        $line = (Paint "$left$($Glyph.H) " 'frame') + (Paint $title 'dim') + (Paint $rest 'frame')
    }
    else { $line = Paint ($left + ([string]$Glyph.H * ($PanelWidth + 2)) + $right) 'frame' }
    Out-Line "  $line"
}

function Get-Wordmark {
    # "DREIERPACK" in a font of 3 x 5 pixels. One line of text shows two rows
    # of pixels, drawn with half blocks.
    $font = @{
        D = '110', '101', '101', '101', '110'
        R = '110', '101', '110', '101', '101'
        E = '111', '100', '110', '100', '111'
        I = '111', '010', '010', '010', '111'
        P = '111', '101', '111', '100', '100'
        A = '010', '101', '111', '101', '101'
        C = '011', '100', '100', '100', '011'
        K = '101', '101', '110', '101', '101'
    }
    $lines = '', '', ''
    foreach ($letter in 'DREIERPACK'.ToCharArray()) {
        $pixels = @($font[[string]$letter]) + '000'
        foreach ($row in 0..2) {
            foreach ($col in 0..2) {
                $top = $pixels[$row * 2][$col] -eq '1'
                $bottom = $pixels[$row * 2 + 1][$col] -eq '1'
                if ($top -and $bottom) { $lines[$row] += $Glyph.Full }
                elseif ($top) { $lines[$row] += $Glyph.UpperHalf }
                elseif ($bottom) { $lines[$row] += $Glyph.LowerHalf }
                else { $lines[$row] += ' ' }
            }
            $lines[$row] += ' '
        }
    }
    $lines
}

function Write-Logo($subtitle, $subtitleColor) {
    # Three tiles, one per service, each in its color while the service runs,
    # next to the name in the colors of all three.
    $tiles = '', '', ''
    foreach ($name in $ServiceDefs.Keys) {
        $color = 'frame'
        if ((Get-Procs $name).Count) { $color = $name }
        $tiles[0] += (Paint ([string]$Glyph.LowerHalf * 4) $color) + ' '
        $tiles[1] += (Paint ([string]$Glyph.Full * 4) $color) + ' '
        $tiles[2] += (Paint ([string]$Glyph.UpperHalf * 4) $color) + ' '
    }
    $word = Get-Wordmark
    Out-Line ''
    foreach ($row in 0..2) {
        Out-Line ('   ' + $tiles[$row] + '   ' + (Paint-Gradient $word[$row] @('apache', 'mailpit', 'mariadb')))
    }
    Out-Line ((' ' * 21) + (Paint $subtitle $subtitleColor))
    Out-Line ''
}

function Write-Summary($text) {
    # One line: the small tiles as they are now, and what just happened.
    $tiles = foreach ($name in $ServiceDefs.Keys) {
        if ((Get-Procs $name).Count) { Paint $Glyph.Tile $name } else { Paint $Glyph.Tile 'frame' }
    }
    Write-Host ''
    Write-Host ('  ' + ($tiles -join ' ') + '  ' + $text)
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Processes and ports
# ---------------------------------------------------------------------------

function Get-Procs($svc) {
    # No pid files: a service is "ours" when its executable lives in our bin folder.
    $exe = $ServiceDefs[$svc].Exe
    $name = [IO.Path]::GetFileNameWithoutExtension($exe)
    @(Get-Process -Name $name -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe })
}

function Test-Port($port) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        $pending = $client.BeginConnect('127.0.0.1', $port, $null, $null)
        # Loopback answers within a millisecond; a closed port would take ~2 s to refuse.
        if (-not $pending.AsyncWaitHandle.WaitOne(150)) { return $false }
        $client.EndConnect($pending)
        return $true
    }
    catch { return $false }
    finally { $client.Close() }
}

function Get-PortOwner($port) {
    try {
        $conn = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction Stop | Select-Object -First 1
        $proc = Get-Process -Id $conn.OwningProcess -ErrorAction Stop
        $text = "$($proc.ProcessName) (PID $($proc.Id))"
        if ($proc.Path) { $text += " - $($proc.Path)" }
        $text
    }
    catch { 'another program' }
}

function Assert-PortFree($port) {
    if (Test-Port $port) {
        throw "Port $port is already in use by $(Get-PortOwner $port).`n       Stop that program, or pick another port in config.local.psd1."
    }
}

function Wait-Port($svc, $seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        Show-Progress $svc 'starting'
        if (Test-Port $ServiceDefs[$svc].Port) { return $true }
        if ((Get-Procs $svc).Count -eq 0) { return $false }
        Start-Sleep -Milliseconds 120
    }
    $false
}

function Send-ShutdownEvent($names) {
    # Apache and MariaDB both listen for a named Windows event to shut down cleanly.
    foreach ($name in $names) {
        try {
            $handle = [Threading.EventWaitHandle]::OpenExisting($name)
            [void]$handle.Set()
            $handle.Close()
            return $true
        }
        catch { }
    }
    $false
}

function Wait-Exit($svc, $seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        if ((Get-Procs $svc).Count -eq 0) { return $true }
        Show-Progress $svc 'stopping'
        Start-Sleep -Milliseconds 150
    }
    $false
}

# ---------------------------------------------------------------------------
# Configuration files (regenerated from templates/ on every start)
# ---------------------------------------------------------------------------

function Expand-Template($name, $vars) {
    $text = [IO.File]::ReadAllText((Join-Path $Dir.templates $name))
    foreach ($key in $vars.Keys) { $text = $text.Replace("{{$key}}", [string]$vars[$key]) }
    $text
}

function Get-DocRoot {
    $docRoot = [string]$Cfg.DocRoot
    if (-not [IO.Path]::IsPathRooted($docRoot)) { $docRoot = Join-Path $Root $docRoot }
    $docRoot
}

function Test-Ipv6Loopback {
    try {
        $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::IPv6Loopback, 0)
        $listener.Start()
        $listener.Stop()
        $true
    }
    catch { $false }
}

function Update-CaBundle($refresh) {
    # PHP's curl has no access to the Windows certificate store, so without a
    # CA file every HTTPS request fails. We give it Mozilla's list plus whatever
    # Windows trusts (company proxies, local CAs like mkcert).
    $mozilla = Join-Path $Dir.etc 'cacert-mozilla.pem'
    if ($refresh -or -not (Test-Path $mozilla)) {
        try {
            Invoke-WebRequest -Uri 'https://curl.se/ca/cacert.pem' -OutFile "$mozilla.new" -UserAgent $UserAgent -UseBasicParsing
            Move-Item "$mozilla.new" $mozilla -Force
        }
        catch { Warn "php: could not download the CA list from curl.se ($($_.Exception.Message))" }
    }

    $pem = New-Object Text.StringBuilder
    if (Test-Path $mozilla) { [void]$pem.Append([IO.File]::ReadAllText($mozilla)) }
    $seen = @{}
    foreach ($store in 'Cert:\LocalMachine\Root', 'Cert:\CurrentUser\Root') {
        foreach ($cert in @(Get-ChildItem $store -ErrorAction SilentlyContinue)) {
            if ($seen.ContainsKey($cert.Thumbprint) -or $cert.NotAfter -lt (Get-Date)) { continue }
            $seen[$cert.Thumbprint] = $true
            $body = [Convert]::ToBase64String($cert.RawData, 'InsertLineBreaks')
            [void]$pem.Append("`n-----BEGIN CERTIFICATE-----`n$body`n-----END CERTIFICATE-----`n")
        }
    }
    Write-Text (Join-Path $Dir.etc 'cacert.pem') $pem.ToString()
}

function Write-Configs {
    foreach ($n in 'etc', 'logs', 'tmp', 'data') { New-Item -ItemType Directory -Force $Dir[$n] | Out-Null }
    $phpDir = Join-Path $Dir.bin 'php'
    $docRoot = Get-DocRoot

    # "localhost" resolves to ::1 first on Windows. Listening on IPv4 only costs
    # every such connection two seconds, so bind both loopback addresses.
    $httpPort = $Cfg.Ports.Http
    if ($Cfg.Lan) {
        $listenOn = @('')
        $bind = '*'
    }
    else {
        $listenOn = @('127.0.0.1:')
        $bind = '127.0.0.1'
        if (Test-Ipv6Loopback) {
            $listenOn += '[::1]:'
            $bind += ',::1'
        }
    }
    $listen = @($listenOn | ForEach-Object { "Listen $_$httpPort" }) -join "`n"
    $listenHttps = @($listenOn | ForEach-Object { "Listen $_$($Cfg.Ports.Https) https" }) -join "`n    "

    $vars = @{
        APACHE_DIR   = Slash (Join-Path $Dir.bin 'apache')
        PHP_DIR      = Slash $phpDir
        MARIADB_DIR  = Slash (Join-Path $Dir.bin 'mariadb')
        ETC          = Slash $Dir.etc
        LOGS         = Slash $Dir.logs
        TMP          = Slash $Dir.tmp
        DATA         = Slash $Dir.data
        DOCROOT      = Slash $docRoot
        LISTEN       = $listen
        BIND         = $bind
        HTTP_PORT    = $httpPort
        LISTEN_HTTPS = $listenHttps
        HTTPS_PORT   = $Cfg.Ports.Https
        SSL_DIR      = Slash $Ssl.Dir
        DB_PORT      = $Cfg.Ports.MariaDb
        SMTP_PORT    = $Cfg.Ports.Smtp
        MAIL_UI_PORT = $Cfg.Ports.MailUi
    }

    if (Get-InstalledVersion 'mariadb') {
        Write-Text (Join-Path $Dir.etc 'my.ini') (Expand-Template 'my.ini' $vars)
    }

    if ((Get-InstalledVersion 'apache') -and (Get-InstalledVersion 'php')) {
        if (-not (Test-Path $docRoot)) { throw "Document root not found: $docRoot" }

        # PHP: its own development defaults plus our block on top.
        $extensions = @()
        foreach ($ext in $Cfg.PhpExtensions) {
            if (-not (Test-Path (Join-Path $phpDir "ext\php_$ext.dll"))) {
                Warn "php: extension '$ext' is not part of this PHP build - skipped"
            }
            elseif ($ext -eq 'opcache' -or $ext -eq 'xdebug') { $extensions += "zend_extension=$ext" }
            else { $extensions += "extension=$ext" }
        }
        $vars.EXTENSIONS = $extensions -join "`n"
        $vars.PHP_INI = @($Cfg.PhpIni.Keys | Sort-Object | ForEach-Object { "$_ = $($Cfg.PhpIni[$_])" }) -join "`n"
        Update-CaBundle $false
        $base = [IO.File]::ReadAllText((Join-Path $phpDir 'php.ini-development'))
        $phpIni = $base + "`n" + (Expand-Template 'php.ini' $vars)
        Write-Text (Join-Path $Dir.etc 'php.ini') $phpIni
        # A copy next to php.exe, which is where PHP looks on its own: Composer,
        # IDEs and build scripts that call bin\php\php.exe get the same settings.
        Write-Text (Join-Path $phpDir 'php.ini') $phpIni

        # Apache: PHP 8 ships php8apache2_4.dll / php_module, PHP 7 php7apache2_4.dll / php7_module.
        $sapi = Get-ChildItem $phpDir -Filter 'php*apache2_4.dll' | Select-Object -First 1
        if (-not $sapi) { throw "This PHP build has no Apache module (php*apache2_4.dll) in $phpDir." }
        $module = 'php_module'
        if ($sapi.Name -like 'php7*') { $module = 'php7_module' }
        $vars.PHP_MODULE = "LoadModule $module " + (Quote (Slash $sapi.FullName))
        $vars.MODULES = @($Cfg.ApacheModules | ForEach-Object { "LoadModule ${_}_module modules/mod_$_.so" }) -join "`n"

        # phpMyAdmin: its config file lives in its own folder, so write it there.
        $defines = @()
        $pmaDir = Join-Path $Dir.bin 'phpmyadmin'
        $vars.PMA_DIR = Slash $pmaDir
        if ($Cfg.PhpMyAdmin -and (Get-InstalledVersion 'phpmyadmin')) {
            $defines += 'Define PHPMYADMIN'
            New-Item -ItemType Directory -Force (Join-Path $Dir.tmp 'phpmyadmin') | Out-Null
            Write-Text (Join-Path $pmaDir 'config.inc.php') (Expand-Template 'phpmyadmin.config.inc.php' $vars)
        }
        if (Test-Https) { $defines += 'Define HTTPS' }
        $vars.DEFINES = $defines -join "`n"
        Write-Text (Join-Path $Dir.etc 'httpd.conf') (Expand-Template 'httpd.conf' $vars)
    }
}

# ---------------------------------------------------------------------------
# HTTPS ("dp ssl")
#
# A certificate authority of our own signs a certificate for the names and
# addresses of this machine. Browsers accept it once they trust the authority:
# Windows after "dp ssl", a phone after installing ca.crt. Everything is in
# data\ssl, and HTTPS is on exactly when the authority exists there.
# ---------------------------------------------------------------------------

function Test-Https { (Test-Path $Ssl.CaCert) -and (Test-Path $Ssl.CaKey) }

function Get-HostName { [Net.Dns]::GetHostName().ToLower() }

function Get-LanInfo {
    # Addresses other devices can reach, and the DNS suffixes the network adds
    # to the host name. Only adapters with a gateway count: that leaves out
    # the virtual switches of WSL and Hyper-V.
    $addresses = @()
    $suffixes = @()
    try {
        $domain = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().DomainName
        if ($domain) { $suffixes += $domain.ToLower() }
        foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ($nic.OperationalStatus -ne 'Up' -or $nic.NetworkInterfaceType -eq 'Loopback') { continue }
            $props = $nic.GetIPProperties()
            if (-not $props.GatewayAddresses.Count) { continue }
            if ($props.DnsSuffix) { $suffixes += $props.DnsSuffix.ToLower() }
            foreach ($unicast in $props.UnicastAddresses) {
                if ($unicast.Address.AddressFamily -eq 'InterNetwork') { $addresses += $unicast.Address.ToString() }
            }
        }
    }
    catch { }
    @{ Addresses = @($addresses | Select-Object -Unique); Suffixes = @($suffixes | Select-Object -Unique) }
}

function Get-SslNames {
    # What the certificate is valid for, as OpenSSL writes it: DNS:name, IP:address.
    $hostName = Get-HostName
    $lan = Get-LanInfo
    $names = @('DNS:localhost', 'IP:127.0.0.1', 'IP:::1', "DNS:$hostName", "DNS:$hostName.local")
    foreach ($suffix in $lan.Suffixes) { $names += "DNS:$hostName.$suffix" }
    foreach ($address in $lan.Addresses) { $names += "IP:$address" }
    foreach ($entry in @($Cfg.SslNames | Where-Object { $null -ne $_ })) {
        $entry = [string]$entry
        $ip = $null
        $isIp = ($entry -match '^\d+\.\d+\.\d+\.\d+$' -or $entry.Contains(':')) -and [Net.IPAddress]::TryParse($entry, [ref]$ip)
        # The entry ends up in a config file for OpenSSL, so nothing but names and addresses.
        if ($entry -notmatch '^[A-Za-z0-9._*:-]+$' -or ($entry.Contains(':') -and -not $isIp)) {
            throw "SslNames: '$entry' is not a host name or an address."
        }
        if ($isIp) { $names += "IP:$entry" } else { $names += "DNS:$($entry.ToLower())" }
    }
    # Ordinal order: the same list in Windows PowerShell and PowerShell 7.
    $names = [string[]]@($names | Where-Object { $_ -match '^(DNS|IP):[A-Za-z0-9._*:-]+$' } | Select-Object -Unique)
    [Array]::Sort($names, [StringComparer]::Ordinal)
    $names
}

function Get-OpenSslExe {
    $exe = Join-Path $Dir.bin 'apache\bin\openssl.exe'
    if (-not (Test-Path $exe)) { throw 'Apache is not installed. Run: dp install' }
    $exe
}

function Invoke-OpenSsl([string[]]$arguments) {
    # The openssl.exe that comes with Apache, with the config file we wrote for
    # it - the machine's own OPENSSL_CONF may point at a file that is gone.
    $exe = Get-OpenSslExe
    $keep = $env:OPENSSL_CONF
    $env:OPENSSL_CONF = Join-Path $Dir.tmp 'openssl.cnf'
    try { $result = Invoke-Native $exe $arguments }
    finally { $env:OPENSSL_CONF = $keep }
    if ($result.Code -ne 0) { throw "openssl failed:`n$($result.Output)" }
}

function Write-OpenSslConf($names) {
    New-Item -ItemType Directory -Force $Dir.tmp | Out-Null
    $conf = @"
[req]
distinguished_name = dn
prompt = no

[dn]
CN = dreierpack

[v3_ca]
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash

[v3_server]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
subjectAltName = $(@($names) -join ', ')
"@
    $file = Join-Path $Dir.tmp 'openssl.cnf'
    Write-Text $file $conf
    $file
}

function Get-SslCertificate($path) {
    New-Object Security.Cryptography.X509Certificates.X509Certificate2 -ArgumentList $path
}

function Remove-SslScratch {
    # Keys and requests are made in tmp\ and moved from there. tmp\ is also
    # PHP's folder for sessions and uploads, so exactly our files and no pattern.
    foreach ($name in 'ssl-ca.key', 'ssl-ca.crt', 'ssl-server.key', 'ssl-server.csr', 'ssl-server.crt') {
        $file = Join-Path $Dir.tmp $name
        if (Test-Path $file) { Remove-Item $file -Force }
    }
}

function New-SslAuthority {
    # The key that signs everything else. It never leaves data\ssl.
    $conf = Write-OpenSslConf @('DNS:localhost')
    $key = Join-Path $Dir.tmp 'ssl-ca.key'
    $cert = Join-Path $Dir.tmp 'ssl-ca.crt'
    try {
        Invoke-OpenSsl @(
            'req', '-x509', '-new', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-noenc',
            '-sha256', '-days', '3650', '-subj', "/CN=dreierpack local CA ($(Get-HostName))",
            '-config', $conf, '-extensions', 'v3_ca', '-keyout', $key, '-out', $cert
        )
        New-Item -ItemType Directory -Force $Ssl.Dir | Out-Null
        Move-Item $key $Ssl.CaKey -Force
        Move-Item $cert $Ssl.CaCert -Force
    }
    finally { Remove-SslScratch }
}

function Update-SslCertificate($force) {
    # Issues the server certificate when there is none, when the names or
    # addresses of this machine changed, or when it is about to expire.
    # Returns whether it did. The authority stays as it is, so no device has
    # to trust anything again.
    $names = Get-SslNames
    $due = $force -or -not ((Test-Path $Ssl.Cert) -and (Test-Path $Ssl.Key) -and (Test-Path $Ssl.Names))
    if (-not $due) {
        try {
            $stored = ([IO.File]::ReadAllText($Ssl.Names) -replace "`r", '').Trim()
            $due = $stored -ne ($names -join "`n") -or (Get-SslCertificate $Ssl.Cert).NotAfter -lt (Get-Date).AddDays(30)
        }
        catch { $due = $true }
    }
    if ((Get-SslCertificate $Ssl.CaCert).NotAfter -lt (Get-Date).AddDays(30)) {
        Warn 'https: the certificate authority expires soon - run "dp ssl remove" and "dp ssl", then install it on your devices again'
    }
    if (-not $due) { return $false }

    $conf = Write-OpenSslConf $names
    $key = Join-Path $Dir.tmp 'ssl-server.key'
    $request = Join-Path $Dir.tmp 'ssl-server.csr'
    $cert = Join-Path $Dir.tmp 'ssl-server.crt'
    # A random, positive serial number: browsers reject two certificates of one
    # authority that share a number.
    $bytes = New-Object byte[] 8
    $random = [Security.Cryptography.RandomNumberGenerator]::Create()
    $random.GetBytes($bytes)
    $random.Dispose()
    $bytes[0] = $bytes[0] -band 0x7F
    $serial = '0x' + (@($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
    try {
        Invoke-OpenSsl @(
            'req', '-new', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-noenc',
            '-subj', "/CN=$(Get-HostName)", '-config', $conf, '-keyout', $key, '-out', $request
        )
        Invoke-OpenSsl @(
            'x509', '-req', '-in', $request, '-CA', $Ssl.CaCert, '-CAkey', $Ssl.CaKey, '-set_serial', $serial,
            '-days', '397', '-sha256', '-extfile', $conf, '-extensions', 'v3_server', '-out', $cert
        )
        # Only a certificate that checks out replaces the one in use.
        Invoke-OpenSsl @('verify', '-CAfile', $Ssl.CaCert, $cert)
        Move-Item $key $Ssl.Key -Force
        Move-Item $cert $Ssl.Cert -Force
        Write-Text $Ssl.Names ($names -join "`n")
    }
    finally { Remove-SslScratch }
    $true
}

function Test-SslTrusted {
    if (-not (Test-Path $Ssl.CaCert)) { return $false }
    $thumbprint = (Get-SslCertificate $Ssl.CaCert).Thumbprint
    (Test-Path "Cert:\CurrentUser\Root\$thumbprint") -or (Test-Path "Cert:\LocalMachine\Root\$thumbprint")
}

function Edit-RootStore($action) {
    # Adds the authority to, or removes it from, the trusted roots of the
    # current user. Windows asks the user to confirm either; "No" is not an error.
    $store = New-Object Security.Cryptography.X509Certificates.X509Store('Root', 'CurrentUser')
    try {
        $store.Open('ReadWrite')
        $ca = Get-SslCertificate $Ssl.CaCert
        if ($action -eq 'add') { $store.Add($ca) } else { $store.Remove($ca) }
        $true
    }
    catch { $false }
    finally { $store.Close() }
}

function Add-SslTrust {
    if (Test-SslTrusted) { return $true }
    Step 'https: Windows asks whether to trust the certificate authority - choose "Yes"'
    [void](Edit-RootStore 'add')
    Test-SslTrusted
}

function Remove-SslTrust {
    $thumbprint = (Get-SslCertificate $Ssl.CaCert).Thumbprint
    if (-not (Test-Path "Cert:\CurrentUser\Root\$thumbprint")) { return }
    Step 'https: Windows asks whether to remove the certificate authority - choose "Yes"'
    [void](Edit-RootStore 'remove')
    if (Test-Path "Cert:\CurrentUser\Root\$thumbprint") {
        Warn 'https: the certificate authority is still trusted by Windows. Remove it in certmgr.msc under "Trusted Root Certification Authorities".'
    }
}

function Get-HttpsUrl($hostName) {
    if (-not $hostName) { $hostName = 'localhost' }
    $https = "https://$hostName"
    if ($Cfg.Ports.Https -ne 443) { $https += ":$($Cfg.Ports.Https)" }
    $https
}

function Show-SslSummary {
    $lan = Get-LanInfo
    $hostName = Get-HostName
    Write-Host ''
    foreach ($name in @('localhost', $hostName) + $lan.Addresses) {
        Write-Host ('  ' + (Paint (Get-HttpsUrl $name) 'apache'))
    }
    Write-Host ''
    if (Test-SslTrusted) { Write-Host ('  ' + (Paint 'Windows trusts the CA.' 'ok')) }
    else { Write-Host ('  ' + (Paint 'Windows does not trust the CA yet - run: dp ssl' 'warn')) }
    if (-not (Get-Procs 'apache').Count) { Write-Host ('  ' + (Paint 'Apache is not running - start it with: dp start' 'dim')) }

    Write-Host ''
    if (-not $Cfg.Lan) {
        Write-Host ('  ' + (Paint 'Lan = $false: other devices cannot connect. Set Lan = $true in config.local.psd1.' 'dim'))
        Write-Host ''
        return
    }
    $source = $hostName
    if ($lan.Addresses.Count) { $source = $lan.Addresses[0] }
    if ($Cfg.Ports.Http -ne 80) { $source += ":$($Cfg.Ports.Http)" }
    Write-Host '  A phone or another machine has to install the CA once. Open there:'
    Write-Host ('    ' + (Paint "http://$source/dreierpack-ca.crt" 'apache'))
    Write-Host (Paint '    Android: Settings, search for "CA certificate", install the downloaded file' 'dim')
    Write-Host (Paint '    iOS:     install the profile in Settings, then switch it on under' 'dim')
    Write-Host (Paint '             General > About > Certificate Trust Settings' 'dim')
    Write-Host ''
}

function Invoke-Ssl($arguments) {
    $arguments = @($arguments)
    if ($arguments.Count -gt 1 -or ($arguments.Count -eq 1 -and $arguments[0] -notin '--no-trust', 'remove')) {
        throw 'Usage: dp ssl [--no-trust | remove]'
    }
    $restart = [bool](Get-Procs 'apache').Count

    if ($arguments -contains 'remove') {
        if (-not (Test-Path $Ssl.Dir)) { Step 'https: was not set up'; return }
        # Apache first: it must not look for files that are about to go.
        if ($restart) { Invoke-Stop @('apache') $true }
        if (Test-Path $Ssl.CaCert) { Remove-SslTrust }
        Remove-Item $Ssl.Dir -Recurse -Force
        Step 'https: removed the certificates - HTTPS is off'
    }
    else {
        # Both can fail, and should do so before anything is created.
        [void](Get-OpenSslExe)
        [void](Get-SslNames)
        $new = -not (Test-Https)
        if ($new) {
            New-SslAuthority
            Step 'https: created the certificate authority'
        }
        if (Update-SslCertificate $new) { Step 'https: created the certificate' }
        if ($arguments -notcontains '--no-trust') { [void](Add-SslTrust) }
    }

    if ($restart) {
        Invoke-Stop @('apache') $true
        Invoke-Start @('apache')
        Clear-Progress
    }
    if (Test-Https) { Show-SslSummary }
}

# ---------------------------------------------------------------------------
# Start / stop
# ---------------------------------------------------------------------------

function Start-Hidden($exe, $arguments) {
    # A hidden window of its own, so the service survives closing this terminal.
    Start-Process -FilePath $exe -ArgumentList $arguments -WorkingDirectory $Root -WindowStyle Hidden
}

function Set-PhpOpenSslConf {
    # PHP creates keys (openssl_pkey_new, VAPID keys for web push) only when it
    # finds an openssl.cnf. On Windows it looks in a folder that does not exist,
    # or follows a variable another stack left behind. Hand it its own file.
    $conf = Join-Path $Dir.bin 'php\extras\ssl\openssl.cnf'
    if (Test-Path $conf) { $env:OPENSSL_CONF = $conf }
}

function Start-Apache {
    $exe = $ServiceDefs.apache.Exe
    $conf = Join-Path $Dir.etc 'httpd.conf'
    # PHP extensions (curl, intl, ...) need the DLLs in the PHP folder.
    $phpDir = Join-Path $Dir.bin 'php'
    if (($env:PATH -split ';') -notcontains $phpDir) { $env:PATH = "$phpDir;$env:PATH" }
    Set-PhpOpenSslConf

    $check = Invoke-Native $exe @('-t', '-f', $conf)
    if ($check.Code -ne 0) { throw "Apache rejected its configuration:`n$($check.Output)" }
    Start-Hidden $exe ('-f ' + (Quote $conf))
}

function Start-MariaDb {
    $bin = Join-Path $Dir.bin 'mariadb\bin'
    $data = Join-Path $Dir.data 'mariadb'
    if (-not (Test-Path (Join-Path $data 'mysql'))) {
        Step 'mariadb: creating the data directory'
        $init = Invoke-Native (Join-Path $bin 'mariadb-install-db.exe') @("--datadir=$data")
        if ($init.Code -ne 0) { throw "mariadb-install-db failed:`n$($init.Output)" }
    }
    Start-Hidden $ServiceDefs.mariadb.Exe ('--defaults-file=' + (Quote (Join-Path $Dir.etc 'my.ini')))
}

function Update-MariaDbTables {
    # After a version change the system tables need mariadb-upgrade once.
    $version = Get-InstalledVersion 'mariadb'
    $data = Join-Path $Dir.data 'mariadb'
    foreach ($name in 'mariadb_upgrade_info', 'mysql_upgrade_info') {
        $info = Join-Path $data $name
        if ((Test-Path $info) -and ((Get-Content $info -Raw).Trim() -like "$version*")) { return }
    }
    Step 'mariadb: upgrading system tables'
    $ini = Join-Path $Dir.etc 'my.ini'
    $upgrade = Invoke-Native (Join-Path $Dir.bin 'mariadb\bin\mariadb-upgrade.exe') @("--defaults-file=$ini", '--user=root')
    if ($upgrade.Code -ne 0) {
        Warn 'mariadb-upgrade failed (root password set?). Run it yourself:'
        Warn "  bin\mariadb\bin\mariadb-upgrade.exe --defaults-file=etc\my.ini -u root -p"
    }
}

function Start-Mailpit {
    $data = Join-Path $Dir.data 'mailpit'
    New-Item -ItemType Directory -Force $data | Out-Null
    $arguments = @(
        '--smtp', "127.0.0.1:$($Cfg.Ports.Smtp)",
        '--listen', "127.0.0.1:$($Cfg.Ports.MailUi)",
        '--database', (Quote (Join-Path $data 'mailpit.db')),
        '--log-file', (Quote (Join-Path $Dir.logs 'mailpit.log'))
    ) -join ' '
    Start-Hidden $ServiceDefs.mailpit.Exe $arguments
}

function Start-One($svc) {
    if ((Get-Procs $svc).Count) {
        if (-not $Fancy) { Step "${svc}: already running" }
        return
    }
    if (-not (Test-Path $ServiceDefs[$svc].Exe)) { throw "$svc is not installed. Run: dp install" }

    Assert-PortFree $ServiceDefs[$svc].Port
    if ($svc -eq 'mailpit') { Assert-PortFree $Cfg.Ports.MailUi }
    if ($svc -eq 'apache' -and (Test-Https)) {
        Assert-PortFree $Cfg.Ports.Https
        if (Update-SslCertificate $false) { Step 'https: new certificate - names, addresses or expiry changed' }
    }
    Show-Progress $svc 'starting'

    switch ($svc) {
        'apache'  { Start-Apache }
        'mariadb' { Start-MariaDb }
        'mailpit' { Start-Mailpit }
    }

    if (-not (Wait-Port $svc 40)) {
        $log = Join-Path $Dir.logs $ServiceDefs[$svc].Log
        $tail = ''
        if (Test-Path $log) { $tail = (Get-Content $log -Tail 15) -join "`n" }
        Stop-One $svc $true
        throw "$svc did not come up. Last lines of logs\$($ServiceDefs[$svc].Log):`n$tail"
    }
    if ($svc -eq 'mariadb') { Update-MariaDbTables }
    $Progress.Lit[$svc] = $true
    # In a terminal the status panel that follows says it.
    if (-not $Fancy) { Step "${svc}: started" }
}

function Stop-One($svc, $quiet) {
    $procs = Get-Procs $svc
    if (-not $procs.Count) {
        if (-not $quiet -and -not $Fancy) { Step "${svc}: not running" }
        return
    }
    if (-not $quiet) { Show-Progress $svc 'stopping' }

    # Ask nicely first, then insist.
    $asked = $false
    foreach ($proc in $procs) {
        $id = $proc.Id
        if ($svc -eq 'apache') { $names = @("ap${id}_shutdown", "Global\ap${id}_shutdown") }
        elseif ($svc -eq 'mariadb') { $names = @("MariaDBShutdown$id", "MySQLShutdown$id") }
        else { $names = @() }
        if (Send-ShutdownEvent $names) { $asked = $true }
    }
    $grace = 0
    if ($asked -and $svc -eq 'mariadb') { $grace = 60 }
    elseif ($asked) { $grace = 10 }

    if (-not (Wait-Exit $svc $grace)) {
        if ($asked) { Warn "${svc}: no clean shutdown within $grace s - ending the process" }
        foreach ($try in 1..20) {
            $left = Get-Procs $svc
            if (-not $left.Count) { break }
            $left | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 150
        }
    }
    $Progress.Lit[$svc] = $false
    $Progress.Stopped += $svc
    if (-not $quiet -and -not $Fancy) { Step "${svc}: stopped" }
}

# ---------------------------------------------------------------------------
# Downloads
# ---------------------------------------------------------------------------

function Get-Json($url) { Invoke-RestMethod -Uri $url -UserAgent $UserAgent }

function Get-PhpRelease {
    $base = 'https://downloads.php.net/~windows/releases/'
    $json = Get-Json ($base + 'releases.json')
    $lines = @($json.PSObject.Properties.Name | Where-Object { $_ -match '^\d+\.\d+$' } | Sort-Object { [version]$_ })
    $line = [string]$Cfg.Php
    if ($line -eq 'latest') { $line = $lines[-1] }
    if ($lines -notcontains $line) { throw "PHP '$line' is not available. Choose one of: $($lines -join ', '), latest." }

    # Thread-safe x64 build - the one that contains the Apache module.
    $entry = $json.$line
    $build = $entry.PSObject.Properties | Where-Object { $_.Name -match '^ts-.*-x64$' } | Select-Object -First 1
    if (-not $build) { throw "PHP $line has no thread-safe x64 build for Windows." }

    $release = @{ Version = $entry.version; Url = $base + $build.Value.zip.path; Sha256 = $build.Value.zip.sha256; Hint = $null }
    if ([version]$lines[-1] -gt [version]$line) {
        $release.Hint = "PHP $($lines[-1]) exists - set Php = '$($lines[-1])' in config.local.psd1 to switch"
    }
    $release
}

function Get-MariaDbRelease {
    $api = 'https://downloads.mariadb.org/rest-api/mariadb/'
    $majors = @((Get-Json $api).major_releases)
    $stable = @($majors | Where-Object { $_.release_status -eq 'Stable' } | Sort-Object { [version]$_.release_id })
    $line = [string]$Cfg.MariaDb
    if ($line -eq 'latest') { $line = $stable[-1].release_id }
    $known = @($majors | ForEach-Object { $_.release_id })
    if ($known -notcontains $line) { throw "MariaDB '$line' is not available. Choose one of: $($known -join ', '), latest." }

    $releases = (Get-Json "$api$line/").releases
    $release = $null
    foreach ($version in @($releases.PSObject.Properties.Name | Sort-Object { [version]$_ } -Descending)) {
        $file = $releases.$version.files | Where-Object { $_.file_name -match '^mariadb-[\d.]+-winx64\.zip$' } | Select-Object -First 1
        if ($file) {
            $release = @{
                Version = $version
                Url     = $file.file_download_url -replace '^http:', 'https:'
                Sha256  = $file.checksum.sha256sum
                Hint    = $null
            }
            break
        }
    }
    if (-not $release) { throw "MariaDB $line has no Windows zip package." }

    $lts = @($stable | Where-Object { $_.release_support_type -eq 'Long Term Support' })
    if ($lts.Count -and [version]$lts[-1].release_id -gt [version]$line) {
        $newest = $lts[-1].release_id
        $release.Hint = "MariaDB $newest (LTS) exists - set MariaDb = '$newest' in config.local.psd1 to switch"
    }
    $release
}

function Get-ApacheRelease {
    # Apache has no official Windows binaries; Apache Lounge is the build the
    # PHP project itself recommends. There is no API, so read the download page.
    $site = 'https://www.apachelounge.com'
    $html = (Invoke-WebRequest -Uri "$site/download/" -UserAgent $UserAgent -UseBasicParsing).Content
    $match = [regex]::Match($html, 'href="(/download/[^"]+/httpd-(\d+\.\d+\.\d+)-(\d+)-win64-[^"]+\.zip)"', 'IgnoreCase')
    if (-not $match.Success) { throw 'Could not find the current Apache build on apachelounge.com.' }
    @{
        Version = $match.Groups[2].Value + '-' + $match.Groups[3].Value
        Url     = $site + $match.Groups[1].Value
        Sha256  = $null
        Hint    = $null
    }
}

function Get-MailpitRelease {
    $latest = Get-Json 'https://api.github.com/repos/axllent/mailpit/releases/latest'
    $asset = $latest.assets | Where-Object { $_.name -eq 'mailpit-windows-amd64.zip' } | Select-Object -First 1
    if (-not $asset) { throw 'The latest Mailpit release has no Windows package.' }
    $sha = $null
    if ([string]$asset.digest -match '^sha256:(.+)$') { $sha = $Matches[1] }
    @{ Version = $latest.tag_name.TrimStart('v'); Url = $asset.browser_download_url; Sha256 = $sha; Hint = $null }
}

function Get-PhpMyAdminRelease {
    $version = (Get-Json 'https://www.phpmyadmin.net/home_page/version.json').version
    $url = "https://files.phpmyadmin.net/phpMyAdmin/$version/phpMyAdmin-$version-all-languages.zip"
    # The checksum file is served as a binary download, so decode it ourselves.
    $sha = (Invoke-WebRequest -Uri "$url.sha256" -UserAgent $UserAgent -UseBasicParsing).Content
    if ($sha -is [byte[]]) { $sha = [Text.Encoding]::ASCII.GetString($sha) }
    $sha = ([string]$sha).Trim() -split '\s+' | Select-Object -First 1
    if ($sha -notmatch '^[0-9a-f]{64}$') { throw 'phpmyadmin: could not read the checksum from phpmyadmin.net.' }
    @{ Version = $version; Url = $url; Sha256 = $sha; Hint = $null }
}

function Get-Release($name) {
    switch ($name) {
        'phpmyadmin' { Get-PhpMyAdminRelease }
        'apache'  { Get-ApacheRelease }
        'php'     { Get-PhpRelease }
        'mariadb' { Get-MariaDbRelease }
        'mailpit' { Get-MailpitRelease }
    }
}

function Get-File($url, $target) {
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        # curl ships with Windows 10+ and draws a progress bar.
        & $curl.Source --location --fail --show-error --progress-bar --user-agent $UserAgent --output $target $url
        if ($LASTEXITCODE -ne 0) { throw "Download failed: $url" }
    }
    else {
        Invoke-WebRequest -Uri $url -OutFile $target -UserAgent $UserAgent -UseBasicParsing
    }
}

function Get-Package($name, $release) {
    # Downloads, verifies and unpacks into cache\. Returns the program folder.
    New-Item -ItemType Directory -Force $Dir.cache | Out-Null
    $zip = Join-Path $Dir.cache "$name.zip"
    $stage = Join-Path $Dir.cache $name
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }

    Step "${name}: downloading $($release.Version)"
    Get-File $release.Url $zip
    if ($release.Sha256) {
        $hash = (Get-FileHash $zip -Algorithm SHA256).Hash
        if ($hash -ne $release.Sha256) {
            Remove-Item $zip -Force
            throw "${name}: checksum mismatch - the download is corrupt or was tampered with."
        }
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $stage)
    Remove-Item $zip -Force

    $marker = $Components[$name].Marker
    $hit = Get-ChildItem $stage -Recurse -File -Filter (Split-Path $marker -Leaf) |
        Where-Object { $_.FullName.EndsWith('\' + $marker, [StringComparison]::OrdinalIgnoreCase) } |
        Sort-Object { $_.FullName.Length } | Select-Object -First 1
    if (-not $hit) { throw "${name}: unexpected archive layout ($marker not found)." }
    $hit.FullName.Substring(0, $hit.FullName.Length - $marker.Length - 1)
}

function Install-Package($name, $release, $source) {
    # Swaps bin\<name> for the unpacked folder; puts the old one back if anything fails.
    New-Item -ItemType Directory -Force $Dir.bin | Out-Null
    $target = Join-Path $Dir.bin $name
    $old = "$target.old"
    if (Test-Path $old) { Remove-Item $old -Recurse -Force }
    if (Test-Path $target) {
        try { Rename-Item $target "$name.old" }
        catch { throw "${name}: bin\$name is in use. Close programs using it and try again." }
    }
    try {
        Move-Item $source $target
        Write-Text (Join-Path $target '.version') $release.Version
    }
    catch {
        if (Test-Path $target) { Remove-Item $target -Recurse -Force }
        if (Test-Path $old) { Rename-Item $old $name }
        throw
    }
    if (Test-Path $old) { Remove-Item $old -Recurse -Force }
    $stage = Join-Path $Dir.cache $name
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    if (-not (Get-ChildItem $Dir.cache -Force)) { Remove-Item $Dir.cache -Force }
}

function Test-VcRuntime {
    $key = 'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64'
    (Test-Path $key) -and ((Get-ItemProperty $key).Installed -eq 1)
}

function Install-Missing($services) {
    $missing = @(Get-NeededComponents $services | Where-Object { -not (Get-InstalledVersion $_) })
    if (-not $missing.Count) { return }
    foreach ($name in $missing) {
        $release = Get-Release $name
        Install-Package $name $release (Get-Package $name $release)
        Step "${name}: installed $($release.Version)"
    }
    if (($missing -contains 'apache') -and -not (Test-VcRuntime)) {
        Warn 'Apache and PHP need the Microsoft Visual C++ Redistributable (x64).'
        Warn "Install it from $VcRedistUrl"
    }
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

function Get-HttpUrl {
    $http = 'http://localhost'
    if ($Cfg.Ports.Http -ne 80) { $http += ":$($Cfg.Ports.Http)" }
    $http
}

function Get-WebUrl {
    # The address to open in a browser: HTTPS once it is set up.
    if (Test-Https) { Get-HttpsUrl } else { Get-HttpUrl }
}

function Show-Status {
    $http = Get-HttpUrl
    $web = $http
    if (Test-Https) { $web += '  ' + (Get-HttpsUrl) }
    $info = @{
        apache  = $web
        php     = 'Apache module; CLI: dp php'
        mariadb = "127.0.0.1:$($Cfg.Ports.MariaDb)  user root, no password"
        mailpit = "http://localhost:$($Cfg.Ports.MailUi)  SMTP 127.0.0.1:$($Cfg.Ports.Smtp)"
        phpmyadmin = "$http/phpmyadmin  logged in as root"
    }
    Clear-Progress
    if ($Fancy) { Show-Panel $http; return }
    Write-Host ''
    foreach ($name in $Components.Keys) {
        $version = Get-InstalledVersion $name
        if ($name -eq 'phpmyadmin' -and -not $Cfg.PhpMyAdmin) { continue }
        if (-not $version) { $version = '-' }
        $state = ''
        $color = 'DarkGray'
        if ($ServiceDefs.Contains($name)) {
            if (-not (Test-Path $ServiceDefs[$name].Exe)) { $state = 'not installed' }
            elseif ((Get-Procs $name).Count) { $state = 'running'; $color = 'Green' }
            else { $state = 'stopped' }
        }
        Write-Host ('  {0,-12}{1,-16}' -f $name, $version) -NoNewline
        Write-Host ('{0,-15}' -f $state) -ForegroundColor $color -NoNewline
        Write-Host $info[$name] -ForegroundColor DarkGray
    }
    Write-Host ''
}

function Show-Panel($http) {
    # The status as a framed panel: services on top, where to reach them below.
    $running = @{}
    foreach ($svc in $ServiceDefs.Keys) { $running[$svc] = Get-Procs $svc }
    $count = @($ServiceDefs.Keys | Where-Object { $running[$_].Count }).Count
    if ($count -eq $ServiceDefs.Count) { Write-Logo 'all services running' 'ok' }
    elseif ($count -eq 0) { Write-Logo 'stopped' 'dim' }
    else { Write-Logo "$count of $($ServiceDefs.Count) services running" 'warn' }

    Write-Rule $Glyph.TopLeft $Glyph.TopRight 'services'
    # Each service, followed by what runs inside it (PHP and phpMyAdmin in Apache).
    $order = foreach ($svc in $ServiceDefs.Keys) {
        $svc
        $Components.Keys | Where-Object { $_ -ne $svc -and $Components[$_].Service -eq $svc }
    }
    foreach ($name in $order) {
        if ($name -eq 'phpmyadmin' -and -not $Cfg.PhpMyAdmin) { continue }
        $version = Get-InstalledVersion $name
        $svc = $Components[$name].Service
        $up = [bool]$running[$svc].Count
        $textColor = 'dim'
        if ($up) { $textColor = 'text' }

        if (-not $ServiceDefs.Contains($name)) {
            # PHP and phpMyAdmin live inside Apache.
            $state = 'in Apache'; $note = ''
            if (-not $version) { $version = '-'; $state = 'not installed' }
            elseif ($name -eq 'php') { $note = 'CLI: dp php' }
            Write-Row @((Cell '' 2), (Cell "$($Glyph.Branch) $name" 14 $textColor), (Cell $version 16 $textColor), (Cell $state 14 'dim'), (Cell $note 18 'dim'))
            continue
        }
        if (-not $version) {
            Write-Row @((Cell $Glyph.Cross 2 'warn'), (Cell $name 14 'text' $true), (Cell '-' 16 'dim'), (Cell 'not installed' 14 'warn'))
        }
        elseif ($up) {
            $age = Format-Age ($running[$svc] | Sort-Object StartTime | Select-Object -First 1).StartTime
            $memory = '{0:N0} MB' -f (($running[$svc] | Measure-Object WorkingSet64 -Sum).Sum / 1MB)
            Write-Row @((Cell $Glyph.Dot 2 $name), (Cell $name 14 'text' $true), (Cell $version 16 'text'), (Cell 'running' 14 'ok' $true), (Cell $age 9 'dim'), (Cell $memory -9 'dim'))
        }
        else {
            Write-Row @((Cell $Glyph.Ring 2 'dim'), (Cell $name 14 'dim'), (Cell $version 16 'dim'), (Cell 'stopped' 14 'dim'))
        }
    }

    Write-Rule $Glyph.Left $Glyph.Right 'addresses'
    $rows = @(
        @{ Label = 'web'; Service = 'apache'; Needs = 'apache'; Url = $http; Note = '' }
        @{ Label = 'phpMyAdmin'; Service = 'apache'; Needs = 'phpmyadmin'; Url = "$http/phpmyadmin"; Note = 'root, no login' }
        @{ Label = 'mail'; Service = 'mailpit'; Needs = 'mailpit'; Url = "http://localhost:$($Cfg.Ports.MailUi)"; Note = "SMTP 127.0.0.1:$($Cfg.Ports.Smtp)" }
        @{ Label = 'database'; Service = 'mariadb'; Needs = 'mariadb'; Url = "127.0.0.1:$($Cfg.Ports.MariaDb)"; Note = 'root, no password' }
    )
    if (Test-Https) {
        $note = 'CA not trusted'
        if (Test-SslTrusted) { $note = 'CA trusted' }
        $https = @{ Label = 'https'; Service = 'apache'; Needs = 'apache'; Url = (Get-HttpsUrl); Note = $note }
        $rows = @($rows[0], $https) + $rows[1..($rows.Count - 1)]
    }
    foreach ($row in $rows) {
        if (-not (Get-InstalledVersion $row.Needs)) { continue }
        if ($row.Needs -eq 'phpmyadmin' -and -not $Cfg.PhpMyAdmin) { continue }
        $urlColor = 'dim'
        if ($running[$row.Service].Count) { $urlColor = $row.Service }
        Write-Row @((Cell $row.Label 12 'dim'), (Cell $row.Url 32 $urlColor), (Cell $row.Note 20 'dim'))
    }
    Write-Rule $Glyph.BottomLeft $Glyph.BottomRight
    Out-Line ''
}

function Invoke-Start($services) {
    Install-Missing $services
    Write-Configs
    foreach ($svc in $services) { Start-One $svc }
}

function Invoke-Stop($services, $silent) {
    # Reverse order, without touching the caller's list.
    $list = @($services)
    $Progress.Stopped = @()
    for ($i = $list.Count - 1; $i -ge 0; $i--) { Stop-One $list[$i] $false }
    Clear-Progress
    if ($Fancy -and -not $silent) {
        $text = 'nothing was running'
        if ($Progress.Stopped.Count) { $text = 'stopped ' + ($Progress.Stopped -join ', ') }
        Write-Summary $text
    }
}

# ---------------------------------------------------------------------------
# Live view: the status panel on a screen of its own, refreshed every second,
# with keys to start and stop services, open the addresses and follow a log.
# ---------------------------------------------------------------------------

function Get-Running {
    @($ServiceDefs.Keys | Where-Object { (Get-Procs $_).Count })
}

function Show-Dashboard {
    $Dash.Lines = New-Object 'Collections.Generic.List[string]'
    Show-Panel (Get-HttpUrl)

    # The empty line below the panel is where messages and progress appear.
    $Dash.Lines.RemoveAt($Dash.Lines.Count - 1)
    $width = [Console]::WindowWidth
    $message = $Dash.Message
    if ($message.Length -gt $width - 4) { $message = $message.Substring(0, $width - 7) + '...' }
    if ($Dash.Progress) { Out-Line $Dash.Progress } else { Out-Line ('  ' + (Paint $message $Dash.MessageColor)) }

    $all = 'start all'
    if ((Get-Running).Count) { $all = 'stop all' }
    $log = 'log'
    if ($Dash.Log) { $log = 'log: ' + ($Dash.Log -replace '\.log$|-error', '' -replace '^apache-', '') }
    $keys = @(
        @(@('S', $all), @('R', 'restart'), @('1', 'apache'), @('2', 'mariadb'), @('3', 'mailpit')),
        @(@('W', 'web'), @('P', 'phpMyAdmin'), @('M', 'mail'), @('L', $log), @('Q', 'quit'), @('X', 'stop + quit'))
    )
    foreach ($row in $keys) {
        Out-Line ('  ' + (@($row | ForEach-Object { (Paint $_[0] 'text' $true) + ' ' + (Paint $_[1] 'dim') }) -join '   '))
    }

    # What is left of the window shows the end of the chosen log.
    $room = [Console]::WindowHeight - $Dash.Lines.Count - 3
    if ($Dash.Log -and $room -ge 2) {
        Out-Line ''
        $title = "$($Glyph.H)$($Glyph.H) logs\$($Dash.Log) "
        Out-Line ('  ' + (Paint $title 'dim') + (Paint ([string]$Glyph.H * [math]::Max(0, $PanelWidth + 4 - $title.Length)) 'frame'))
        $file = Join-Path $Dir.logs $Dash.Log
        $tail = @()
        if (Test-Path $file) { $tail = @(Get-Content $file -Tail $room -ErrorAction SilentlyContinue) }
        if (-not $tail.Count) { Out-Line ('  ' + (Paint '(nothing yet)' 'dim')) }
        foreach ($entry in $tail) {
            $text = ([string]$entry) -replace '[\x00-\x1f]', ' '
            if ($text.Length -gt $width - 4) { $text = $text.Substring(0, $width - 7) + '...' }
            $color = 'dim'
            if ($text -match '(?i)fatal|error|crit') { $color = 'bad' }
            elseif ($text -match '(?i)warn|deprecated') { $color = 'warn' }
            Out-Line ('  ' + (Paint $text $color))
        }
    }

    # One write for the whole screen: from the top left, every line cleared
    # to its end, the rest of the screen cleared after the last one.
    $lines = @($Dash.Lines | Select-Object -First ([Console]::WindowHeight - 1))
    $Dash.Lines = $null
    Write-Host ("$Esc[H" + ($lines -join "$Esc[K`r`n") + "$Esc[K$Esc[J") -NoNewline
}

function Invoke-DashboardKey($char) {
    $names = @($ServiceDefs.Keys)
    switch ($char) {
        's' {
            if ((Get-Running).Count) { Invoke-Stop $names $true } else { Invoke-Start @($Cfg.Services) }
        }
        'r' {
            Invoke-Stop @($Cfg.Services) $true
            Invoke-Start @($Cfg.Services)
        }
        { $_ -in '1', '2', '3' } {
            $svc = $names[[int]$char - 1]
            if ((Get-Procs $svc).Count) { Stop-One $svc $false } else { Invoke-Start @($svc) }
        }
        { $_ -in 'w', 'p', 'm' } {
            $target = @{
                w = @('apache', (Get-WebUrl))
                p = @('apache', ((Get-WebUrl) + '/phpmyadmin'))
                m = @('mailpit', "http://localhost:$($Cfg.Ports.MailUi)")
            }[$char]
            if ((Get-Procs $target[0]).Count) { Start-Process $target[1] }
            else { Warn "$($target[0]) is not running" }
        }
        'l' {
            $logs = @('', 'php-error.log', 'apache-error.log', 'apache-access.log', 'mariadb.log', 'mailpit.log')
            $Dash.Log = $logs[([array]::IndexOf($logs, $Dash.Log) + 1) % $logs.Count]
        }
    }
}

function Invoke-Dashboard {
    $Dash.Active = $true
    $Dash.Message = ''
    $ctrlC = [Console]::TreatControlCAsInput
    [Console]::TreatControlCAsInput = $true
    # A screen of its own: what was in the terminal before comes back on leaving.
    Write-Host "$Esc[?1049h$Esc[?25l$Esc[2J" -NoNewline
    try {
        $size = ''
        $due = Get-Date
        while ($true) {
            $now = "$([Console]::WindowWidth)x$([Console]::WindowHeight)"
            if ($now -ne $size) {
                $size = $now
                $due = Get-Date
                Write-Host "$Esc[2J" -NoNewline
            }
            if ((Get-Date) -ge $due) {
                Show-Dashboard
                $due = (Get-Date).AddSeconds(1)
            }
            if (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 50; continue }

            $key = [Console]::ReadKey($true)
            $char = ([string]$key.KeyChar).ToLower()
            if ($char -eq 'q' -or $key.Key -eq 'Escape' -or $key.KeyChar -eq [char]3) { break }
            $Dash.Message = ''
            try {
                Invoke-DashboardKey $char
                if ($char -eq 'x') { Invoke-Stop @($ServiceDefs.Keys) $true; break }
            }
            catch {
                $Dash.Message = ($_.Exception.Message -replace '\s*\r?\n\s*', ' ')
                $Dash.MessageColor = 'bad'
            }
            $Dash.Progress = ''
            $due = Get-Date
        }
    }
    finally {
        Write-Host "$Esc[?25h$Esc[?1049l" -NoNewline
        [Console]::TreatControlCAsInput = $ctrlC
        $Dash.Active = $false
        $Progress.Shown = $false
    }

    $running = Get-Running
    if ($running.Count) { Write-Summary (($running -join ', ') + (Paint ' still running - stop with: dp stop' 'dim')) }
    else { Write-Summary (Paint 'everything stopped' 'dim') }
}

function Invoke-Update($checkOnly) {
    $todo = @()
    Write-Host ''
    foreach ($name in (Get-NeededComponents $Cfg.Services)) {
        $release = Get-Release $name
        $current = Get-InstalledVersion $name
        $svcColor = $Components[$name].Service
        if ($current -eq $release.Version) {
            if ($Fancy) { Write-Host ('  ' + (Paint $Glyph.Ring 'dim') + (Paint (' {0,-12}{1,-16}up to date' -f $name, $current) 'dim')) }
            else { Write-Host ('  {0,-12}{1,-16}up to date' -f $name, $current) -ForegroundColor DarkGray }
        }
        else {
            $from = $current
            if (-not $from) { $from = 'not installed' }
            if ($Fancy) {
                Write-Host ('  ' + (Paint $Glyph.Dot $svcColor) + (Paint (' {0,-12}' -f $name) 'text' $true) + (Paint ('{0,-16}' -f $from) 'dim') + (Paint "$($Glyph.Arrow) $($release.Version)" 'ok' $true))
            }
            else { Write-Host ('  {0,-12}{1,-16}-> {2}' -f $name, $from, $release.Version) -ForegroundColor Cyan }
            $todo += @{ Name = $name; Release = $release; Current = $current }
        }
        if ($release.Hint) {
            if ($Fancy) { Write-Host ('                ' + (Paint $release.Hint 'dim')) }
            else { Write-Host "              $($release.Hint)" -ForegroundColor DarkGray }
        }
    }
    Write-Host ''
    if ($checkOnly) {
        if ($todo.Count) { Step 'Run "dp update" to install.' }
        return
    }
    Update-Extras
    if (-not $todo.Count) { return }

    $wasRunning = @($ServiceDefs.Keys | Where-Object { (Get-Procs $_).Count })
    foreach ($item in $todo) {
        $name = $item.Name
        $newLine = $false
        if ($name -eq 'mariadb' -and $item.Current) {
            $from = [version](Get-Line $item.Current)
            $to = [version](Get-Line $item.Release.Version)
            if ($to -lt $from) {
                throw "MariaDB cannot open data from a newer line ($($item.Current) -> $($item.Release.Version)). Export your databases, delete data\mariadb and import them again."
            }
            $newLine = $to -gt $from
        }

        # Download first, so a failed download never leaves a service stopped.
        $source = Get-Package $name $item.Release
        Stop-One $Components[$name].Service $true

        $data = Join-Path $Dir.data 'mariadb'
        if ($newLine -and (Test-Path $data)) {
            $backup = Join-Path $Dir.backups ("mariadb-$($item.Current)-" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
            Step "mariadb: new release line - copying data to backups\$(Split-Path $backup -Leaf)"
            New-Item -ItemType Directory -Force $Dir.backups | Out-Null
            Copy-Item $data $backup -Recurse
        }

        Install-Package $name $item.Release $source
        Step "${name}: installed $($item.Release.Version)"
    }

    Write-Configs
    foreach ($svc in $wasRunning) {
        if (-not (Get-Procs $svc).Count) { Start-One $svc }
    }
    Show-Status
}

function Update-Extras {
    # Things "dp update" refreshes even when no program changed.
    if (Get-InstalledVersion 'php') {
        New-Item -ItemType Directory -Force $Dir.etc | Out-Null
        Update-CaBundle $true
    }
}

function Show-Logs($arguments) {
    $follow = $arguments -contains '-f'
    $name = @($arguments | Where-Object { $_ -ne '-f' })[0]
    $files = @{ apache = 'apache-error.log'; access = 'apache-access.log'; php = 'php-error.log'; mariadb = 'mariadb.log'; mailpit = 'mailpit.log' }
    if ($name -and -not $files.ContainsKey($name) -and $ServiceAlias.ContainsKey($name)) { $name = $ServiceAlias[$name] }
    if (-not $name -or -not $files.ContainsKey($name)) { throw "Usage: dp logs <$(@($files.Keys | Sort-Object) -join '|')> [-f]" }
    $file = Join-Path $Dir.logs $files[$name]
    if (-not (Test-Path $file)) { Step "No log yet: logs\$($files[$name])"; return }
    if ($follow) { Get-Content $file -Tail 20 -Wait } else { Get-Content $file -Tail 40 }
}

function Show-Help {
    $text = @'

  dreierpack - Apache + PHP, MariaDB and Mailpit for local development

  dp                         live view: status, logs, keys to start and stop
  dp start   [service ...]   start everything (first run downloads it)
  dp stop    [service ...]   stop everything
  dp restart [service ...]   stop and start, picks up config changes
  dp status                  what is installed and running, printed once
  dp update  [--check]       update to the newest versions
  dp install                 download only, start nothing
  dp logs <name> [-f]        apache | access | php | mariadb | mailpit
  dp ssl     [remove]        HTTPS with a certificate of your own (or off again)
  dp php ...                 PHP command line with the same php.ini
  dp mysql ...               MariaDB client, logged in as root

  In a terminal, start and restart end in the live view. Q leaves it and
  the services keep running; add -d to skip it.

  Services: apache, mariadb, mailpit.
  phpMyAdmin: http://localhost/phpmyadmin (root, no login).
  HTTPS: "dp ssl" sets it up - https://localhost, and the same for phones.
  Settings: config.psd1 shows what can be changed - put your changes into
            config.local.psd1.

'@
    if (-not $Fancy) { Write-Host $text; return }

    $lines = @($text -split "`r?`n")
    Write-Logo ($lines[1].Trim() -replace '^dreierpack - ', '') 'dim'
    foreach ($line in $lines[3..($lines.Count - 1)]) {
        if ($line -like '  dp *') {
            # "dp" + command + arguments, then the explanation from column 29 on.
            $parts = $line.Substring(5, 24) -split ' ', 2
            Write-Host ('  ' + (Paint 'dp ' 'dim') + (Paint $parts[0] 'text' $true) + (Paint (' ' + $parts[1]) 'mariadb') + (Paint $line.Substring(29) 'dim'))
        }
        else { Write-Host (Paint $line 'dim') }
    }
}

function Invoke-Main($arguments) {
    $command = ''
    $rest = @()
    if ($arguments.Count -gt 0) { $command = [string]$arguments[0] }
    if ($arguments.Count -gt 1) { $rest = @($arguments[1..($arguments.Count - 1)]) }

    # start and restart end in the live view when there is a terminal to show
    # it in; -d (detach) gives the prompt back instead.
    $live = $Interactive
    if ($command -in 'start', 'restart') {
        if (@($rest | Where-Object { $_ -in '-d', '--detach' }).Count) { $live = $false }
        $rest = @($rest | Where-Object { $_ -notin '-d', '--detach' })
    }

    switch ($command) {
        '' {
            # Just "dp": the live view, once there is something to show.
            if ($Interactive -and (Get-InstalledVersion 'apache')) { Invoke-Dashboard } else { Show-Help }
        }
        'start' {
            Invoke-Start (Resolve-Services $rest)
            if ($live) { Clear-Progress; Invoke-Dashboard } else { Show-Status }
        }
        'stop' { Invoke-Stop (Resolve-Services $rest) }
        'restart' {
            $services = Resolve-Services $rest
            Invoke-Stop $services $true
            Invoke-Start $services
            if ($live) { Clear-Progress; Invoke-Dashboard } else { Show-Status }
        }
        'status' { Show-Status }
        'install' {
            Install-Missing $Cfg.Services
            Write-Configs
            Show-Status
        }
        'update' { Invoke-Update ($rest -contains '--check') }
        'logs' { Show-Logs $rest }
        'ssl' { Invoke-Ssl $rest }
        'php' {
            $exe = Join-Path $Dir.bin 'php\php.exe'
            if (-not (Test-Path $exe)) { throw 'PHP is not installed. Run: dp install' }
            Write-Configs
            Set-PhpOpenSslConf
            & $exe -c (Join-Path $Dir.etc 'php.ini') @rest
            exit $LASTEXITCODE
        }
        { $_ -in 'mysql', 'mariadb' } {
            $exe = Join-Path $Dir.bin 'mariadb\bin\mariadb.exe'
            if (-not (Test-Path $exe)) { throw 'MariaDB is not installed. Run: dp install' }
            Write-Configs
            & $exe ('--defaults-file=' + (Join-Path $Dir.etc 'my.ini')) --user=root @rest
            exit $LASTEXITCODE
        }
        default { Show-Help }
    }
}

try {
    $Cfg = Read-Config
    $ServiceDefs = [ordered]@{
        apache  = @{ Exe = (Join-Path $Dir.bin 'apache\bin\httpd.exe');     Port = [int]$Cfg.Ports.Http;    Log = 'apache-error.log' }
        mariadb = @{ Exe = (Join-Path $Dir.bin 'mariadb\bin\mariadbd.exe'); Port = [int]$Cfg.Ports.MariaDb; Log = 'mariadb.log' }
        mailpit = @{ Exe = (Join-Path $Dir.bin 'mailpit\mailpit.exe');      Port = [int]$Cfg.Ports.Smtp;    Log = 'mailpit.log' }
    }
    $Fancy = Test-Fancy
    try { $Interactive = $Fancy -and -not [Console]::IsOutputRedirected -and -not [Console]::IsInputRedirected }
    catch { $Interactive = $false }
    foreach ($svc in $ServiceDefs.Keys) { $Progress.Lit[$svc] = [bool](Get-Procs $svc).Count }
    Invoke-Main $args
}
catch {
    Clear-Progress
    Write-Host ''
    if ($Fancy) { Write-Host ('  ' + (Paint "$($Glyph.Cross) error" 'bad' $true) + '  ' + (Paint $_.Exception.Message 'text')) }
    else { Write-Host "  error: $($_.Exception.Message)" -ForegroundColor Red }
    Write-Host ''
    exit 1
}
finally {
    # Ctrl+C in the middle of the progress line: give the cursor back.
    Clear-Progress
}
