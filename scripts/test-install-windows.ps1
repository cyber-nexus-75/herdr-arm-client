$ErrorActionPreference = "Stop"
. "$PSScriptRoot\install-windows.ps1"

function Assert($Condition, $Message) {
    if (-not $Condition) { throw $Message }
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) "herdr-install-test-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $binary = Join-Path $tmp "build.exe"
    $icon = Join-Path $tmp "icon.svg"
    $destination = Join-Path $tmp "Programs\herdr-app"
    Set-Content -LiteralPath $binary -Value "first build"
    Set-Content -LiteralPath $icon -Value "icon"
    Install-HerdrAppFiles $binary $icon $destination
    Assert ((Get-Content "$destination\herdr-app.exe") -eq "first build") "First install lost the binary"
    Assert ((Get-Content "$destination\herdr-app.svg") -eq "icon") "First install lost the icon"
    Assert (Test-Path "$destination\uninstall.ps1") "First install lost the uninstaller"

    Set-Content -LiteralPath $binary -Value "new build"
    Install-HerdrAppFiles $binary $icon $destination
    Assert ((Get-Content "$destination\herdr-app.exe") -eq "new build") "Replacement kept the old binary"
    Assert ((Get-ChildItem (Split-Path $destination)).Count -eq 1) "Replacement left temporary files"

    # Fail the promotion, then the rollback too, using real moves otherwise.
    function Rename-Item {
        param($LiteralPath, $NewName)
        $script:moves++
        if ($script:failMoves -contains $script:moves) { throw "injected move failure $script:moves" }
        Microsoft.PowerShell.Management\Rename-Item -LiteralPath $LiteralPath -NewName $NewName
    }
    foreach ($failures in @(@(2), @(2, 3))) {
        $script:moves = 0
        $script:failMoves = $failures
        $errorText = $null
        try { Install-HerdrAppFiles $binary $icon $destination }
        catch { $errorText = $_.ToString() }
        Assert ($null -ne $errorText) "Failed installation reported success"
        if ($failures.Count -eq 1) {
            Assert ((Get-Content "$destination\herdr-app.exe") -eq "new build") "Rollback lost the previous build"
        } else {
            $backup = Get-ChildItem (Split-Path $destination) -Directory -Filter "herdr-app.old-*"
            Assert ($backup.Count -eq 1) "Failed rollback lost the backup"
            Assert ($errorText.Contains($backup.FullName)) "Failed rollback did not report the backup path"
            Assert ((Get-Content "$($backup.FullName)\herdr-app.exe") -eq "new build") "Failed rollback damaged the backup"
        }
        Assert (-not (Get-ChildItem (Split-Path $destination) -Directory -Filter "herdr-app.install-*")) "Failed install left staging files"
    }
    Write-Host "Installer file replacement and rollback checks passed."

    # distribution/install.ps1 maps the host's architecture to a release target.
    # It runs inside `& { }`, so it cannot be dot-sourced; it is evaluated here
    # in this process, where stubbing the architecture variables takes effect (a
    # child process gets them from the OS, not from the parent's environment).
    $installer = Get-Content -Raw (Join-Path $PSScriptRoot "..\distribution\install.ps1")
    $releases = Join-Path $tmp "releases"
    New-Item -ItemType Directory -Force (Join-Path $releases "app") | Out-Null
    # No targets at all: the run must fail at target selection, before any download.
    '{"version":"9.9.9","targets":{}}' | Set-Content (Join-Path $releases "app\latest.json")
    $env:HERDR_RELEASES_URL = "file:///" + ($releases -replace '\\', '/')
    $saved = @{ arch = $env:PROCESSOR_ARCHITECTURE; w6432 = $env:PROCESSOR_ARCHITEW6432 }
    try {
        $cases = @(
            @{ why = "an Arm host picks the Arm build";             arch = "ARM64"; w6432 = $null;   want = "no build for windows-aarch64 yet" },
            @{ why = "an x64-emulated shell on Arm still picks it"; arch = "AMD64"; w6432 = "ARM64"; want = "no build for windows-aarch64 yet" },
            @{ why = "an x64 host keeps the x64 build";             arch = "AMD64"; w6432 = $null;   want = "no build for windows-x86_64 yet" },
            @{ why = "an unknown architecture still fails";         arch = "ARM7";  w6432 = "ARM7";  want = "no build for ARM7 Windows yet" }
        )
        foreach ($case in $cases) {
            $env:PROCESSOR_ARCHITECTURE = $case.arch
            if ($case.w6432) { $env:PROCESSOR_ARCHITEW6432 = $case.w6432 }
            else { Remove-Item Env:PROCESSOR_ARCHITEW6432 -ErrorAction SilentlyContinue }
            $text = $null
            try { Invoke-Expression $installer | Out-Null } catch { $text = $_.Exception.Message }
            Assert ($null -ne $text -and $text.Contains($case.want)) ("Architecture mapping failed: $($case.why) (got: $text)")
        }
    } finally {
        $env:PROCESSOR_ARCHITECTURE = $saved.arch
        if ($saved.w6432) { $env:PROCESSOR_ARCHITEW6432 = $saved.w6432 } else { Remove-Item Env:PROCESSOR_ARCHITEW6432 -ErrorAction SilentlyContinue }
        Remove-Item Env:HERDR_RELEASES_URL -ErrorAction SilentlyContinue
    }
    Write-Host "Installer architecture mapping checks passed."

} finally {
    Remove-Item Function:Rename-Item -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $tmp -Recurse -Force
}
