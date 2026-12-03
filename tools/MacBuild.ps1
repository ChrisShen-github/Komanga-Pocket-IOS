param(
    [Parameter(Position = 0)]
    [string]$MacTarget,
    [switch]$UsePassword,
    [switch]$DemoScreens,
    [switch]$ReadingChecks
)

$ErrorActionPreference = 'Stop'
$projectRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$settings = @{}
$settingsPath = Join-Path $projectRoot 'preview.local.psd1'
if (Test-Path -LiteralPath $settingsPath) {
    $settings = Import-PowerShellDataFile -LiteralPath $settingsPath
}
if (!$MacTarget) { $MacTarget = $settings.MacHost }
if ($MacTarget -notmatch '^[A-Za-z0-9_.-]+@[A-Za-z0-9][A-Za-z0-9.-]+$') {
    throw 'Pass the Mac address as user@host, or set MacHost in preview.local.psd1.'
}

$buildRoot = Join-Path $projectRoot '.mac-build'
$runName = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$run = New-Item -ItemType Directory -Path (Join-Path $buildRoot $runName) -Force
$runPath = $run.FullName
$knownHosts = Join-Path $buildRoot 'known_hosts'
$identityOptions = ''
if ($settings.MacHost -eq $MacTarget) {
    if ($settings.KnownHostsFile) { $knownHosts = $settings.KnownHostsFile }
    if (!$UsePassword -and $settings.IdentityFile -and (Test-Path -LiteralPath $settings.IdentityFile -ErrorAction SilentlyContinue)) {
        $identityOptions = ' -o BatchMode=yes -o IdentitiesOnly=yes -i "' + $settings.IdentityFile + '"'
    }
}
$archive = Join-Path $runPath 'source.tar'
$remoteLog = Join-Path $runPath 'remote.log'
Set-Content -LiteralPath (Join-Path $buildRoot 'latest-run.txt') -Value $runName -Encoding ASCII

$archiveFiles = @('KomangaPocket', 'KomangaPocket.xcodeproj', 'KomangaPocket-Info.plist', 'tools/mac-build.sh')
if ($ReadingChecks) { $archiveFiles += @('tests/ReadingProgressChecks.swift', 'tests/ReadingModelChecks.swift', 'tests/MediaReadingChecks.swift', 'tests/OfflineQueueChecks.swift') }
& tar.exe -cf $archive -C $projectRoot @archiveFiles
if ($LASTEXITCODE -ne 0) {
    throw 'Unable to prepare the Komanga Pocket source archive.'
}

$captureMode = if ($DemoScreens) { 'demo' } else { 'connection' }
$checkMode = if ($ReadingChecks) { 'reading-checks' } else { 'skip-checks' }
$remoteCommand = 'stage=$(mktemp -d /tmp/komanga-pocket.XXXXXXXX) && /usr/bin/tar -xf - -C $stage && exec /bin/bash $stage/tools/mac-build.sh $stage ' + $captureMode + ' ' + $checkMode
$sshPath = Join-Path $env:WINDIR 'System32\OpenSSH\ssh.exe'
$transportPath = Join-Path $runPath 'transport.cmd'
$transport = @"
@echo off
"$sshPath" -T -o ConnectTimeout=10 -o StrictHostKeyChecking=ask -o UpdateHostKeys=no -o "UserKnownHostsFile=$knownHosts"$identityOptions $MacTarget "$remoteCommand" < "$archive" > "$remoteLog"
exit /b %ERRORLEVEL%
"@
[System.IO.File]::WriteAllText($transportPath, (($transport -split '\r?\n') -join [Environment]::NewLine) + [Environment]::NewLine, [System.Text.Encoding]::ASCII)

if ($identityOptions) {
    Write-Host 'Using the configured Mac SSH identity.'
} else {
    Write-Host 'Enter the Mac login password at the SSH prompt. Characters are not echoed.'
}
Write-Host "Project build folder: $runPath"
& $env:ComSpec /d /c $transportPath
$result = $LASTEXITCODE

$summaryLines = [System.Collections.Generic.List[string]]::new()
if (Test-Path -LiteralPath $remoteLog) {
    foreach ($line in [System.IO.File]::ReadLines($remoteLog)) {
        if ($line -match '^KOMANGA_IMAGE_(onboarding-light|onboarding-dark|home|library|detail|reader|me)=(.+)$') {
            $screen = $Matches[1]
            $png = [Convert]::FromBase64String($Matches[2])
            [System.IO.File]::WriteAllBytes((Join-Path $runPath "$screen.png"), $png)
        } else {
            $summaryLines.Add($line)
            Write-Host $line
        }
    }
}
[System.IO.File]::WriteAllLines((Join-Path $runPath 'build-summary.txt'), $summaryLines)
Set-Content -LiteralPath (Join-Path $runPath 'status.txt') -Value $result -Encoding ASCII
Write-Host "Mac build and simulator exit status: $result"
exit $result
