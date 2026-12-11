# Srin one-line installer for Windows 10 and 11 (stock Windows PowerShell 5.1 and the built-in curl.exe).
#
#   & ([scriptblock]::Create((Invoke-RestMethod 'https://raw.githubusercontent.com/Saswat545/srin/main/get.ps1')))
#
# Downloads the latest release's installer, runs it silently (per user, no admin prompt) and opens Srin.
# Use curl.exe, not curl: in Windows PowerShell 5.1, curl is an alias for Invoke-WebRequest.
#
# Environment:
#   SRIN_VERSION   install that release (for example v0.2.0) instead of the latest
#   SRIN_REPO      GitHub owner/repo with a published Srin release (default Saswat545/srin)
#   SRIN_URL       exact installer URL to use instead (also hosts its .sha256 file)
#   SRIN_NO_OPEN   set to 1 to install without starting Srin
#
# Read from stdin, PowerShell runs each complete statement as soon as it has it, so everything sits in one
# script block that closes on the last line: a download cut off halfway through runs nothing. Keep this file
# ASCII; Windows PowerShell reads piped text in the console code page.

& {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'

  # Keep in step with the "Attach to a draft release" step in .github/workflows/release.yml.
  $name = 'Srin-windows-x64-setup.exe'
  $repo = if ($env:SRIN_REPO) { $env:SRIN_REPO } else { 'Saswat545/srin' }
  $url = $env:SRIN_URL
  if (-not $url) {
    if ($env:SRIN_VERSION) { $url = "https://github.com/$repo/releases/download/$($env:SRIN_VERSION)/$name" }
    else { $url = "https://github.com/$repo/releases/latest/download/$name" }
  }

  if (-not [Environment]::Is64BitOperatingSystem) {
    Write-Host 'error: Srin needs 64-bit Windows.' -ForegroundColor Red
    exit 1
  }

  $tmp = Join-Path ([IO.Path]::GetTempPath()) ('srin-' + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  $setup = Join-Path $tmp $name
  $checksumFile = Join-Path $tmp "$name.sha256"

  try {
    Write-Host 'Srin installer'
    Write-Host "-> downloading $url"
    $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($curl) {
      & $curl.Source -fsSL $url -o $setup
      if ($LASTEXITCODE -ne 0) { throw "download failed: $url (curl exit code $LASTEXITCODE)" }
      & $curl.Source -fsSL "$url.sha256" -o $checksumFile
      if ($LASTEXITCODE -ne 0) { throw 'Could not download the installer checksum.' }
    } else {
      [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
      Invoke-WebRequest -Uri $url -OutFile $setup -UseBasicParsing
      Invoke-WebRequest -Uri "$url.sha256" -OutFile $checksumFile -UseBasicParsing
    }
    if (-not (Test-Path $setup) -or (Get-Item $setup).Length -lt 1MB) { throw "download failed: $url" }
    $expected = (Get-Content -LiteralPath $checksumFile -Raw).Trim() -split '\s+', 2
    if ($expected[0] -notmatch '^[A-Fa-f0-9]{64}$' -or (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash -ne $expected[0]) {
      throw 'The installer checksum did not match.'
    }

    # Close a running copy so the installer can replace it (roamies: its program name before the rename).
    $dirs = foreach ($root in @($env:LOCALAPPDATA, $env:ProgramFiles)) {
      foreach ($folder in @('Srin', 'Jarvis', 'Roamies')) { Join-Path $root $folder }
    }
    Get-Process -Name srin, jarvis, roamies -ErrorAction SilentlyContinue | Where-Object {
      $p = $_.Path; $p -and ($dirs | Where-Object { [IO.Path]::GetDirectoryName($p) -eq $_ })
    } | Stop-Process -Force -ErrorAction SilentlyContinue

    Write-Host '-> installing'
    $proc = Start-Process -FilePath $setup -ArgumentList '/S' -WindowStyle Hidden -Wait -PassThru
    if ($proc.ExitCode -ne 0) { throw "the installer failed (exit code $($proc.ExitCode))" }

    $app = $dirs | ForEach-Object { Join-Path $_ 'srin.exe' } | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $app) { throw 'the installer finished, but Srin is not where it should be' }
    if ($env:SRIN_NO_OPEN -ne '1') { Start-Process -FilePath $app }
    Write-Host "Srin is installed in $(Split-Path $app)" -ForegroundColor Green
  } catch {
    Write-Host "error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
  } finally {
    Remove-Item -LiteralPath $setup,$checksumFile -Force -ErrorAction SilentlyContinue
    if ((Get-ChildItem -LiteralPath $tmp -Force | Measure-Object).Count -eq 0) {
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
  }
}

