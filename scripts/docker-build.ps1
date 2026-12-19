<#
.SYNOPSIS
    Sync Windows checkout into banana-br-work (restoring mode-120000 symlinks,
    mode-100755 executable bits, and LF endings), build Buildroot target(s) in
    banana-buildroot:trixie, verify squashfs symlinks, and optionally restage
    artifacts into dist/.

.EXAMPLE
    .\scripts\docker-build.ps1 -Sync -Target universal -RestageDist
    .\scripts\docker-build.ps1 -FixOnly -Target universal -RestageDist
#>
[CmdletBinding()]
param(
    [switch]$Sync,
    [switch]$FixOnly,
    [string]$Target = "universal",
    [switch]$SkipBuild,
    [switch]$RestageDist,
    [string]$DockerImage = "banana-buildroot:trixie",
    [string]$DockerVolume = "banana-br-work"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$HostScript = Join-Path $PSScriptRoot "sync-docker-work.sh"

# Always refresh /work/scripts/sync-docker-work.sh (pure LF) inside the volume.
$scriptText = [System.IO.File]::ReadAllText($HostScript) -replace "`r`n", "`n"
$scriptText | docker run --rm -i -u builder -v "${DockerVolume}:/work" $DockerImage sh -eu -c '
    mkdir -p /work/scripts
    tr -d "\r" > /work/scripts/sync-docker-work.sh
    chmod 0755 /work/scripts/sync-docker-work.sh
'
if ($LASTEXITCODE -ne 0) { throw "Failed to install sync-docker-work.sh into $DockerVolume" }

if ($Sync) {
    docker run --rm -u builder `
        -v "${DockerVolume}:/work" `
        -v "${RepoRoot}:/host:ro" `
        $DockerImage /work/scripts/sync-docker-work.sh --sync
    if ($LASTEXITCODE -ne 0) { throw "sync-docker-work.sh --sync failed" }
} elseif ($FixOnly -or (-not $SkipBuild)) {
    docker run --rm -u builder `
        -v "${DockerVolume}:/work" `
        $DockerImage /work/scripts/sync-docker-work.sh --fix-only
    if ($LASTEXITCODE -ne 0) { throw "sync-docker-work.sh --fix-only failed" }
}

if (-not $SkipBuild) {
    docker run --rm -u builder -v "${DockerVolume}:/work" $DockerImage `
        make -C /work/src/BananaLinux `
            BUILDROOT_DIR=/work/.buildroot `
            OUT=/work/output `
            PIXELADO_CORES_DIR=/work/src/pixelado-cores `
            $Target
    if ($LASTEXITCODE -ne 0) { throw "Buildroot make $Target failed" }

    # Verify the 4 required rootfs symlinks and /root mode inside rootfs.squashfs via host unsquashfs.
    docker run --rm -u builder -v "${DockerVolume}:/work" $DockerImage sh -eu -c "
        UNSQUASH=/work/output/${Target}/host/bin/unsquashfs
        SQFS=/work/output/${Target}/images/rootfs.squashfs
        out=\"\$(\"\$UNSQUASH\" -ll \"\$SQFS\" etc/asound.conf etc/machine-id root root/.ssh usr/lib/libtheoradec.so.1)\"
        printf '%s\n' \"\$out\"
        printf '%s\n' \"\$out\" | grep -q '^l.*squashfs-root/etc/asound\.conf -> /run/banana/asound\.conf\$'
        printf '%s\n' \"\$out\" | grep -q '^l.*squashfs-root/etc/machine-id -> /run/banana/machine-id\$'
        printf '%s\n' \"\$out\" | grep -q '^l.*squashfs-root/root/\.ssh -> /run/banana/ssh\$'
        printf '%s\n' \"\$out\" | grep -q '^l.*squashfs-root/usr/lib/libtheoradec\.so\.1 -> libtheoradec\.so\.2\$'
        printf '%s\n' \"\$out\" | grep -q '^drwx------.*squashfs-root/root\$'
    "
    if ($LASTEXITCODE -ne 0) { throw "Squashfs symlink/permission verification failed" }
}

if ($RestageDist) {
    $DistDir = Join-Path $RepoRoot "dist"
    New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
    docker run --rm -u builder `
        -v "${DockerVolume}:/work" `
        -v "${DistDir}:/out_dist" `
        $DockerImage sh -eu -c "
            cp -f /work/output/${Target}/images/banana-${Target}.img.gz /out_dist/
            cp -f /work/output/${Target}/images/banana-${Target}-*.update.tar /out_dist/
        "
    if ($LASTEXITCODE -ne 0) { throw "Restaging artifacts into dist/ failed" }

    Get-ChildItem -Path $DistDir -Include "banana-${Target}.img.gz","banana-${Target}-*.update.tar" -File |
        ForEach-Object {
            $h = (Get-FileHash -Algorithm SHA256 -Path $_.FullName).Hash
            Write-Output ("{0}  {1} ({2:N0} B)" -f $h, $_.Name, $_.Length)
        }
}
