# Install every tool that the CustomScripts functions depend on.
#
# Kept at the repository root on purpose: custom-profile.ps1 dot-sources every
# .ps1 under scripts\ on each shell start, so an installer must not live there.
#
# Usage:
#   .\install-tools.ps1              # install whatever is missing
#   .\install-tools.ps1 -DryRun      # only show what would be installed
#   .\install-tools.ps1 -Skip peco,Go
#   .\install-tools.ps1 -IncludeBuildTools   # also VS 2022 Build Tools (large)
#
# Idempotent: tools already on PATH (or modules already installed) are skipped.
[CmdletBinding()]
param(
  [switch]$DryRun,
  [string[]]$Skip = @(),
  [switch]$IncludeBuildTools
)

$ErrorActionPreference = "Stop"

# --- Tool lists ---------------------------------------------------------------

# Name = label, Cmd = executable used to detect an existing install, Id = winget package id
$wingetTools = @(
  @{ Name = "Git";         Cmd = "git";      Id = "Git.Git" }                       # also provides vim.exe used by vi/vim
  @{ Name = "PowerShell";  Cmd = "pwsh";     Id = "Microsoft.PowerShell" }          # sudo runs pwsh.exe
  @{ Name = "gsudo";       Cmd = "gsudo";    Id = "gerardog.gsudo" }                # sudo / su
  @{ Name = "VSCode";      Cmd = "code";     Id = "Microsoft.VisualStudioCode" }    # Repos / ReposRemote editor
  @{ Name = "Go";          Cmd = "go";       Id = "GoLang.Go" }                     # needed to build ghq
  @{ Name = "GitHubCLI";   Cmd = "gh";       Id = "GitHub.cli" }                    # ReposRemote
  @{ Name = "peco";        Cmd = "peco";     Id = "peco.peco" }                     # interactive filter (see fallback below)
  @{ Name = "kubectl";     Cmd = "kubectl";  Id = "Kubernetes.kubectl" }            # k / kk / kubecon
  @{ Name = "IBMCloudCLI"; Cmd = "ibmcloud"; Id = "IBM.Cloud.CLI" }                 # bxlogin
)
if ($IncludeBuildTools) {
  $wingetTools += @{ Name = "BuildTools"; Cmd = $null; Id = "Microsoft.VisualStudio.2022.BuildTools" }
}

# PowerShell modules imported by custom-profile.ps1
$psModules = @("posh-git", "posh-sshell")

# Pinned releases for tools without a working package (see README: winget fails on these here)
$kubectxVersion = "v0.11.0"
$pecoVersion    = "0.6.0"

# --- Helpers ------------------------------------------------------------------

function Test-Skipped([string]$name) { $Skip -contains $name }

function Test-Installed([string]$cmd) {
  if (-not $cmd) { return $false }
  $null -ne (Get-Command $cmd -ErrorAction SilentlyContinue)
}

function Write-Step([string]$msg) { Write-Host $msg -ForegroundColor Cyan }

function Add-UserPath([string]$dir) {
  $current = [Environment]::GetEnvironmentVariable("Path", "User")
  $parts = $current -split ";" | Where-Object { $_ }
  if ($parts -notcontains $dir) {
    [Environment]::SetEnvironmentVariable("Path", (($parts + $dir) -join ";"), "User")
    Write-Host "  added to user PATH: $dir" -ForegroundColor Yellow
  }
  if (($env:Path -split ";") -notcontains $dir) { $env:Path += ";$dir" }
}

# Download a zip release, extract it, and link its exe into ~\bin (same layout as the README)
function Install-ZipTool([string]$name, [string]$url, [string]$exeName) {
  $dest = Join-Path $Env:USERPROFILE "tools\$name"
  $bin  = Join-Path $Env:USERPROFILE "bin"
  $zip  = Join-Path $Env:TEMP "$name.zip"

  if ($DryRun) { Write-Host "  [dry-run] download $url -> $dest"; return }

  Invoke-WebRequest -Uri $url -OutFile $zip
  try {
    New-Item -ItemType Directory -Force -Path $dest, $bin | Out-Null
    Expand-Archive -Path $zip -DestinationPath $dest -Force
  } finally {
    Remove-Item $zip -Force -ErrorAction SilentlyContinue
  }

  # zip layout differs per tool/version, so locate the exe instead of assuming a path
  $exe = Get-ChildItem $dest -Recurse -Filter $exeName | Select-Object -First 1
  if (-not $exe) { throw "$exeName not found after extracting $url" }

  # copy, not symlink: avoids needing Developer Mode / admin for CreateSymbolicLink
  Copy-Item $exe.FullName (Join-Path $bin $exeName) -Force
  Add-UserPath $bin
  Write-Host "  note: verify the SHA256 of the download against the release's checksums." -ForegroundColor DarkGray
}

# --- winget packages ----------------------------------------------------------

if (-not $DryRun -and -not (Test-Installed "winget")) {
  throw "winget is not available. Install 'App Installer' from the Microsoft Store first."
}

$failed = @()

foreach ($tool in $wingetTools) {
  if (Test-Skipped $tool.Name) { Write-Host "skip     $($tool.Name) (-Skip)"; continue }
  if (Test-Installed $tool.Cmd) { Write-Host "ok       $($tool.Name) (already installed)" -ForegroundColor DarkGray; continue }

  Write-Step "install  $($tool.Name) ($($tool.Id))"
  if ($DryRun) { continue }

  winget install --id $tool.Id --exact --source winget --silent `
    --accept-package-agreements --accept-source-agreements
  # 0 = installed; -1978335189 = already installed / no applicable upgrade
  if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) {
    if ($tool.Name -eq "peco") {
      Write-Warning "winget failed for peco (known symlink issue); falling back to the release zip."
      try {
        Install-ZipTool "peco" "https://github.com/peco/peco/releases/download/v$pecoVersion/peco_${pecoVersion}_windows_amd64.zip" "peco.exe"
        continue
      } catch { Write-Warning $_ }
    }
    $failed += $tool.Name
  }
}

# winget updates the machine/user PATH, not this session: refresh so later steps see go/git
$env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")

# --- ghq (go install; winget package is unreliable here) -------------------------

if (Test-Skipped "ghq") { Write-Host "skip     ghq (-Skip)" }
elseif (Test-Installed "ghq") { Write-Host "ok       ghq (already installed)" -ForegroundColor DarkGray }
else {
  Write-Step "install  ghq (go install)"
  if (-not $DryRun) {
    if (Test-Installed "go") {
      go install github.com/x-motemen/ghq@latest
      if ($LASTEXITCODE -ne 0) { $failed += "ghq" }
      else { Add-UserPath (Join-Path (go env GOPATH) "bin") }
    } else {
      Write-Warning "go not found on PATH in this session; open a new terminal and re-run to install ghq."
      $failed += "ghq"
    }
  }
}

# --- kubectx / kubens (not on krew for Windows) -----------------------------------

foreach ($name in "kubectx", "kubens") {
  if (Test-Skipped $name) { Write-Host "skip     $name (-Skip)"; continue }
  if (Test-Installed $name) { Write-Host "ok       $name (already installed)" -ForegroundColor DarkGray; continue }

  Write-Step "install  $name $kubectxVersion"
  try {
    Install-ZipTool $name "https://github.com/ahmetb/kubectx/releases/download/$kubectxVersion/${name}_${kubectxVersion}_windows_x86_64.zip" "$name.exe"
  } catch { Write-Warning $_; $failed += $name }
}

# --- PowerShell modules -------------------------------------------------------------

foreach ($module in $psModules) {
  if (Test-Skipped $module) { Write-Host "skip     $module (-Skip)"; continue }
  if (Get-Module -ListAvailable -Name $module) { Write-Host "ok       $module (already installed)" -ForegroundColor DarkGray; continue }

  Write-Step "install  module $module"
  if ($DryRun) { continue }
  try {
    PowerShellGet\Install-Module $module -Scope CurrentUser -Force -AllowClobber
  } catch { Write-Warning $_; $failed += $module }
}

# --- Summary -------------------------------------------------------------------------

Write-Host ""
if ($DryRun) { Write-Host "Dry run finished; nothing was installed." -ForegroundColor Yellow }
elseif ($failed.Count -gt 0) {
  Write-Host "Finished with failures: $($failed -join ', ')" -ForegroundColor Red
  exit 1
} else {
  Write-Host "Done. Open a new terminal so PATH changes take effect." -ForegroundColor Green
}
