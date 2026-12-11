function Get-Pm5FileUpdateLoginPath {
    param([string]$PreferencesRoot,[string]$DatabasePath)
    $folder = [IO.Path]::GetFullPath($DatabasePath).TrimEnd([char[]]'\/').ToUpperInvariant()
    $stream = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($folder))
    try { $key = (Get-FileHash -InputStream $stream).Hash }
    finally { $stream.Dispose() }
    Join-Path $PreferencesRoot ('login-' + $key + '.json')
}

function Read-Pm5FileUpdateLogin {
    param([string]$PreferencesRoot,[string]$DatabasePath)
    $path = Get-Pm5FileUpdateLoginPath $PreferencesRoot $DatabasePath
    $login = @{ user=''; password=$null; needsReset=$false }
    if ([IO.File]::Exists($path)) {
        try {
            $saved = Read-Utf8Text $path | ConvertFrom-Json -ErrorAction Stop
            $login.user = [string](Get-StateValue $saved 'user' '')
            $encrypted = [string](Get-StateValue $saved 'password' '')
            if ($encrypted) { $login.password = ConvertTo-SecureString -String $encrypted -ErrorAction Stop }
        } catch { $login.needsReset = $true }
    }
    $login
}

function Save-Pm5FileUpdateLogin {
    param([string]$PreferencesRoot,[string]$DatabasePath,[string]$User,[Security.SecureString]$Password)
    $path = Get-Pm5FileUpdateLoginPath $PreferencesRoot $DatabasePath
    # With no supplied key Windows uses DPAPI for the current Windows user.
    $encrypted = if ($Password -and $Password.Length) { ConvertFrom-SecureString -SecureString $Password -ErrorAction Stop } else { '' }
    $json = [ordered]@{user=$User;password=$encrypted} | ConvertTo-Json -Compress
    Write-Utf8TextAtomic -Path $path -Value $json
}
