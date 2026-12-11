# Srin one-line installer for Windows 10 and 11 (stock Windows PowerShell 5.1 and the built-in curl.exe).
#
#   & ([scriptblock]::Create((Invoke-RestMethod 'https://raw.githubusercontent.com/Saswat545/srin/main/get.ps1')))
#
# Installs the latest release for the current Windows user and opens Srin.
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

  $repo = if ($env:SRIN_REPO) { $env:SRIN_REPO } else { 'Saswat545/srin' }
  $archiveName = 'Srin-windows-x64.zip'
  $installerName = 'Srin-windows-x64-setup.exe'
  $url = $env:SRIN_URL
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  if (-not $url) {
    $ref = if ($env:SRIN_VERSION) { "tags/$([Uri]::EscapeDataString($env:SRIN_VERSION))" } else { 'latest' }
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases/$ref" -UserAgent 'Srin-Installer'
    foreach ($name in @($installerName, $archiveName)) {
      $asset = $release.assets | Where-Object name -eq $name | Select-Object -First 1
      $checksum = $release.assets | Where-Object name -eq "$name.sha256" | Select-Object -First 1
      if ($asset -and $checksum) { break }
    }
    if (-not ($asset -and $checksum)) { throw 'This release does not contain a Windows x64 package and checksum.' }
    $url = $asset.browser_download_url
    $checksumUrl = $checksum.browser_download_url
  } else {
    $name = [IO.Path]::GetFileName(([Uri]$url).AbsolutePath)
    $checksumUrl = "$url.sha256"
  }

  if (-not [Environment]::Is64BitOperatingSystem) {
    Write-Host 'error: Srin needs 64-bit Windows.' -ForegroundColor Red
    exit 1
  }

  $isArchive = $name.EndsWith('.zip', [StringComparison]::OrdinalIgnoreCase)
  $name = if ($isArchive) { $archiveName } else { $installerName }
  $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
  $tmp = Join-Path $tempRoot ('srin-' + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $tmp | Out-Null
  $setup = Join-Path $tmp $name
  $checksumFile = Join-Path $tmp "$name.sha256"

  try {
    Write-Host 'Srin installer'
    Write-Host "-> downloading $url"
    $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($curl) {
      & $curl.Source -fsSL $url -o $setup
      if ($LASTEXITCODE -ne 0) { throw "download failed: $url (curl exit code $LASTEXITCODE)" }
      & $curl.Source -fsSL $checksumUrl -o $checksumFile
      if ($LASTEXITCODE -ne 0) { throw 'Could not download the installer checksum.' }
    } else {
      Invoke-WebRequest -Uri $url -OutFile $setup -UseBasicParsing
      Invoke-WebRequest -Uri $checksumUrl -OutFile $checksumFile -UseBasicParsing
    }
    if (-not (Test-Path $setup) -or (Get-Item $setup).Length -lt 1MB) { throw "download failed: $url" }
    $expected = (Get-Content -LiteralPath $checksumFile -Raw).Trim() -split '\s+', 2
    if ($expected[0] -notmatch '^[A-Fa-f0-9]{64}$' -or (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash -ne $expected[0]) {
      throw 'The installer checksum did not match.'
    }

    $appRoot = Join-Path $env:LOCALAPPDATA 'Srin'
    if ($isArchive) {
      # A new version goes into its own directory. The model cache stays beside it.
      $installDir = Join-Path $appRoot ("app-" + $expected[0].Substring(0, 12).ToLowerInvariant())
      $app = Join-Path $installDir 'srin.exe'
      if (-not (Test-Path -LiteralPath $app)) {
        $extracted = Join-Path $tmp 'package'
        Expand-Archive -LiteralPath $setup -DestinationPath $extracted
        foreach ($file in @('srin.exe', 'srin-node.exe', 'srin-voice.exe', 'srin-hands.exe', 'sidecar/sidekick.mjs', 'sidecar/agentrun.mjs')) {
          if (-not (Test-Path -LiteralPath (Join-Path $extracted $file) -PathType Leaf)) { throw "The package is missing $file" }
        }
        New-Item -ItemType Directory -Path $installDir -Force | Out-Null
        # Copy the launcher last so a failed copy can be retried safely.
        Get-ChildItem -LiteralPath $extracted | Where-Object Name -ne 'srin.exe' |
          ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $installDir -Recurse -Force }
        Copy-Item -LiteralPath (Join-Path $extracted 'srin.exe') -Destination $app
      }
    }

    # Only stop copies from the known install directories.
    $dirs = foreach ($root in @($env:LOCALAPPDATA, $env:ProgramFiles)) {
      foreach ($folder in @('Srin', 'Jarvis', 'Roamies')) { Join-Path $root $folder }
    }
    Get-Process -Name srin, jarvis, roamies -ErrorAction SilentlyContinue | Where-Object {
      $p = $_.Path; $p -and ($dirs | Where-Object { $p.StartsWith("$_\", [StringComparison]::OrdinalIgnoreCase) })
    } | Stop-Process -Force -ErrorAction SilentlyContinue

    if ($isArchive) {
      $programs = [Environment]::GetFolderPath('Programs')
      $shell = New-Object -ComObject WScript.Shell
      $shortcut = $shell.CreateShortcut((Join-Path $programs 'Srin.lnk'))
      $shortcut.TargetPath = $app
      $shortcut.Arguments = '--panel'
      $shortcut.WorkingDirectory = $installDir
      $shortcut.Save()
    } else {
      Write-Host '-> installing'
      $proc = Start-Process -FilePath $setup -ArgumentList '/S' -WindowStyle Hidden -Wait -PassThru
      if ($proc.ExitCode -ne 0) { throw "the installer failed (exit code $($proc.ExitCode))" }
      $app = $dirs | ForEach-Object { Join-Path $_ 'srin.exe' } | Where-Object { Test-Path $_ } | Select-Object -First 1
    }
    if (-not $app -or -not (Test-Path -LiteralPath $app)) { throw 'Srin was not installed where expected.' }
    if ($env:SRIN_NO_OPEN -ne '1') { Start-Process -FilePath $app -ArgumentList '--panel' }
    Write-Host "Srin is installed in $(Split-Path $app)" -ForegroundColor Green
  } catch {
    Write-Host "error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
  } finally {
    $resolved = [IO.Path]::GetFullPath($tmp)
    if ((Split-Path -Parent $resolved) -eq $tempRoot -and (Split-Path -Leaf $resolved) -match '^srin-[a-f0-9]{32}$') {
      Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue
    }
  }
}

