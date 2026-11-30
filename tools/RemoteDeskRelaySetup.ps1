# Remote Desk - relay server setup helper (Part A)
#
# What it does (all reversible with option U):
#   - creates a dedicated login key:   %USERPROFILE%\.ssh\remotedesk_relay_ed25519 (+ .pub)
#   - adds a "remotedesk-relay" entry: %USERPROFILE%\.ssh\config (between clearly marked lines)
#   - remembers the server address:    %USERPROFILE%\.ssh\remotedesk_relay_state.txt
#   - trusts the server's fingerprint:  %USERPROFILE%\.ssh\known_hosts (on first login)
# It never touches your other SSH keys or settings.
#
# Run from PowerShell in this folder:
#   powershell -ExecutionPolicy Bypass -File .\RemoteDeskRelaySetup.ps1

$ErrorActionPreference = 'Stop'

$SshDir    = Join-Path $HOME '.ssh'
$KeyPath   = Join-Path $SshDir 'remotedesk_relay_ed25519'
$PubPath   = "$KeyPath.pub"
$ConfigPath = Join-Path $SshDir 'config'
$StatePath = Join-Path $SshDir 'remotedesk_relay_state.txt'
$HostAlias = 'remotedesk-relay'
$BlockStart = '# >>> RemoteDesk relay (added by RemoteDeskRelaySetup - remove with its Undo option)'
$BlockEnd   = '# <<< RemoteDesk relay'
$IonosUrl  = 'https://www.ionos.co.uk/servers/vps'

function Write-Title($text) {
    Write-Host ''
    Write-Host "== $text ==" -ForegroundColor Cyan
}

function Pause-Menu {
    Write-Host ''
    Read-Host 'Press Enter to go back to the menu' | Out-Null
}

function Test-SshTools {
    if (-not (Get-Command ssh -ErrorAction SilentlyContinue) -or -not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
        Write-Host 'The Windows SSH tools are missing.' -ForegroundColor Yellow
        Write-Host 'Turn them on in: Settings > System > Optional features > Add a feature > "OpenSSH Client".'
        return $false
    }
    return $true
}

function Get-SavedIp {
    if (Test-Path $StatePath) { return (Get-Content $StatePath -Raw).Trim() }
    return $null
}

function Copy-PublicKey {
    if (-not (Test-Path $PubPath)) {
        Write-Host 'No key yet - choose option 1 first.' -ForegroundColor Yellow
        return
    }
    Get-Content $PubPath -Raw | Set-Clipboard
    Write-Host 'Public key copied to the clipboard. Paste it into IONOS where it asks for an SSH key:' -ForegroundColor Green
    Write-Host (Get-Content $PubPath -Raw).Trim()
}

function New-RelayKey {
    $ErrorActionPreference = 'Continue'
    Write-Title 'Create login key'
    if (-not (Test-SshTools)) { return }
    if (-not (Test-Path $SshDir)) { New-Item -ItemType Directory -Path $SshDir | Out-Null }

    if (Test-Path $KeyPath) {
        Write-Host 'A Remote Desk relay key already exists - keeping it.' -ForegroundColor Green
    } else {
        Write-Host 'Creating a new key just for the relay.'
        Write-Host 'You will be asked for a passphrase: recommended (you type it when logging in). Press Enter twice for none.'
        & ssh-keygen -t ed25519 -f $KeyPath -C 'remote-desk-relay'
        if (-not (Test-Path $PubPath)) {
            Write-Host 'Key creation did not finish.' -ForegroundColor Red
            return
        }
        Write-Host 'Key created.' -ForegroundColor Green
    }
    Copy-PublicKey
    Write-Host ''
    Write-Host 'Keep the file WITHOUT .pub private. Never send it to anyone.' -ForegroundColor Yellow
}

function Open-Ionos {
    Write-Title 'Order the server'
    Write-Host 'In the IONOS page that opens, choose:'
    Write-Host '  - VPS S+ (the smallest is plenty)'
    Write-Host '  - Operating system: Ubuntu 24.04'
    Write-Host '  - Location: UK'
    Write-Host '  - Monthly contract if offered'
    Write-Host '  - SSH key: paste your public key (option 2 copies it again)'
    Write-Host 'When the server is running, note its IP address and come back to option 4.'
    Start-Process $IonosUrl
}

function Set-ConfigBlock($ip) {
    if (-not (Test-Path $SshDir)) { New-Item -ItemType Directory -Path $SshDir | Out-Null }
    $existing = ''
    if (Test-Path $ConfigPath) { $existing = Get-Content $ConfigPath -Raw }
    if ($null -eq $existing) { $existing = '' }

    # Remove any old block first.
    $pattern = '(?s)' + [regex]::Escape($BlockStart) + '.*?' + [regex]::Escape($BlockEnd) + '\r?\n?'
    $cleaned = $existing -replace $pattern, ''

    $block = @(
        $BlockStart,
        "Host $HostAlias",
        "    HostName $ip",
        '    User root',
        '    IdentityFile ~/.ssh/remotedesk_relay_ed25519',
        '    IdentitiesOnly yes',
        $BlockEnd
    ) -join "`r`n"

    $newContent = ($cleaned.TrimEnd() + "`r`n`r`n" + $block + "`r`n").TrimStart()
    Set-Content -Path $ConfigPath -Value $newContent -Encoding ascii
}

function Save-AndTest {
    # ssh writes normal messages to stderr; don't treat them as errors here.
    $ErrorActionPreference = 'Continue'
    Write-Title 'Save server address and test login'
    if (-not (Test-SshTools)) { return }
    if (-not (Test-Path $KeyPath)) {
        Write-Host 'No key yet - choose option 1 first.' -ForegroundColor Yellow
        return
    }

    $current = Get-SavedIp
    $prompt = 'Server IP address from IONOS'
    if ($current) { $prompt = "$prompt (Enter to keep $current)" }
    $ip = (Read-Host $prompt).Trim()
    if (-not $ip) { $ip = $current }
    if (-not ($ip -match '^\d{1,3}(\.\d{1,3}){3}$')) {
        Write-Host "That doesn't look like an IP address (e.g. 82.165.12.34)." -ForegroundColor Red
        return
    }

    Set-Content -Path $StatePath -Value $ip -Encoding ascii
    Set-ConfigBlock $ip
    Write-Host "Saved. You can now log in any time with:  ssh $HostAlias" -ForegroundColor Green

    Write-Host ''
    Write-Host 'Testing login (accepting the server fingerprint the first time)...'
    $output = & ssh -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new $HostAlias 'echo REMOTE-DESK-OK; lsb_release -ds 2>/dev/null' 2>&1
    $text = ($output | Out-String)
    if ($text -match 'REMOTE-DESK-OK') {
        Write-Host 'Login works.' -ForegroundColor Green
        $lines = $text -split "`n" | Where-Object { $_ -and ($_ -notmatch 'REMOTE-DESK-OK') }
        if ($lines) { Write-Host ('Server: ' + ($lines -join ' ').Trim()) }
        Write-Host 'Part A is done. Tell Claude it is ready (sharing the IP is fine; never share the key).'
    } else {
        Write-Host 'Login failed:' -ForegroundColor Red
        Write-Host $text.Trim()
        Write-Host ''
        Write-Host 'Check: the server is running in IONOS, TCP 22 is allowed in its firewall,'
        Write-Host 'and the SSH key you gave IONOS is this one (option 2 copies it).'
    }
}

function Show-Firewall {
    Write-Title 'Firewall checklist (IONOS panel)'
    Write-Host 'In the server''s firewall settings, allow ONLY:'
    Write-Host '  - TCP 22   (your login)'
    Write-Host '  - TCP 443  (the relay)'
    Write-Host 'Remove any other open ports.'
}

function Show-Status {
    Write-Title 'Status'
    $ok = { param($b) if ($b) { 'yes' } else { 'no' } }
    Write-Host ('Login key created:      ' + (& $ok (Test-Path $KeyPath)))
    $ip = Get-SavedIp
    if ($ip) { Write-Host "Server address saved:   $ip" } else { Write-Host 'Server address saved:   no' }
    $hasBlock = $false
    if (Test-Path $ConfigPath) { $hasBlock = (Get-Content $ConfigPath -Raw) -like "*$BlockStart*" }
    Write-Host ('SSH shortcut added:     ' + (& $ok $hasBlock) + "  (ssh $HostAlias)")
}

function Undo-All {
    $ErrorActionPreference = 'Continue'
    Write-Title 'Undo'
    Write-Host 'This removes everything this tool added on this PC:'
    Write-Host "  - the relay login key ($KeyPath and .pub)"
    Write-Host "  - the '$HostAlias' entry in $ConfigPath"
    Write-Host '  - the saved server address and its trusted fingerprint'
    Write-Host 'Your other SSH keys and settings are not touched.'
    Write-Host ''
    Write-Host 'It does NOT cancel the IONOS server - do that in the IONOS control panel.' -ForegroundColor Yellow
    Write-Host 'After undo, the key on the server no longer matches anything here, so login with it stops working.'
    $answer = Read-Host 'Type UNDO to confirm'
    if ($answer -ne 'UNDO') {
        Write-Host 'Cancelled - nothing changed.'
        return
    }

    $ip = Get-SavedIp
    if ($ip -and (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
        & ssh-keygen -R $ip 2>&1 | Out-Null
        Write-Host "Removed the trusted fingerprint for $ip."
    }
    foreach ($f in @($KeyPath, $PubPath, $StatePath)) {
        if (Test-Path $f) {
            Remove-Item $f -Force
            Write-Host "Deleted $f"
        }
    }
    if (Test-Path $ConfigPath) {
        $content = Get-Content $ConfigPath -Raw
        $pattern = '(?s)\r?\n?' + [regex]::Escape($BlockStart) + '.*?' + [regex]::Escape($BlockEnd) + '\r?\n?'
        $cleaned = ($content -replace $pattern, "`r`n").Trim()
        if ($cleaned) {
            Set-Content -Path $ConfigPath -Value ($cleaned + "`r`n") -Encoding ascii
        } else {
            Remove-Item $ConfigPath -Force   # the file only ever held our entry
        }
        Write-Host "Removed the '$HostAlias' entry from $ConfigPath"
    }
    Write-Host 'Undo complete.' -ForegroundColor Green
}

# ---------- menu ----------
while ($true) {
    Clear-Host
    Write-Host 'Remote Desk - relay server setup (Part A)' -ForegroundColor Cyan
    Write-Host '-----------------------------------------'
    Write-Host '  1  Create login key (and copy it for IONOS)'
    Write-Host '  2  Copy the public key again'
    Write-Host '  3  Open IONOS to order the server'
    Write-Host '  4  Save the server IP and test login'
    Write-Host '  5  Firewall checklist'
    Write-Host '  6  Status'
    Write-Host '  U  Undo everything this tool did'
    Write-Host '  Q  Quit'
    $choice = (Read-Host 'Choose').Trim().ToUpper()
    try {
        switch ($choice) {
            '1' { New-RelayKey; Pause-Menu }
            '2' { Copy-PublicKey; Pause-Menu }
            '3' { Open-Ionos; Pause-Menu }
            '4' { Save-AndTest; Pause-Menu }
            '5' { Show-Firewall; Pause-Menu }
            '6' { Show-Status; Pause-Menu }
            'U' { Undo-All; Pause-Menu }
            'Q' { break }
            default { }
        }
    } catch {
        Write-Host ('Something went wrong: ' + $_.Exception.Message) -ForegroundColor Red
        Pause-Menu
    }
    if ($choice -eq 'Q') { break }
}
