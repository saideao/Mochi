param([string]$Target='all',[switch]$Package,[switch]$Test,
      [string]$UpdateFeed='',[string]$UpdatePublicKey='',
      [switch]$Offline,[string]$SigningKeyFile='')
$ErrorActionPreference='Stop'
Push-Location $PSScriptRoot
try {
    if (($Package -or $Test) -and $Target -ne 'all') { throw 'Test or Package requires a complete build.' }
    if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
        $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
        $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if (-not $vs) { throw 'Install Visual Studio C++ Build Tools with the Windows SDK and CMake.' }
        & "$vs\Common7\Tools\Launch-VsDevShell.ps1" -Arch amd64 -HostArch amd64 -SkipAutomaticLocation | Out-Null
    }
    if ([bool]$UpdateFeed -ne [bool]$UpdatePublicKey -or ($Offline -and $UpdateFeed)) {
        throw 'Use both -UpdateFeed and -UpdatePublicKey together, or -Offline.'
    }
    if ($SigningKeyFile -and (!$Package -or $Offline -or $UpdateFeed)) {
        throw 'Official signing requires -Package and the official update defaults.'
    }
    # Do not accidentally reuse an offline or custom configuration for a release.
    $updates = @('-UMOCHI_UPDATE_FEED','-UMOCHI_UPDATE_KEY')
    if ($Offline -or $UpdateFeed) {
        $updates = @("-DMOCHI_UPDATE_FEED=$UpdateFeed","-DMOCHI_UPDATE_KEY=$UpdatePublicKey")
    }
    & cmake.exe -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=ON @updates
    if ($LASTEXITCODE) { throw 'Configure failed.' }
    & cmake.exe --build build --target $Target --parallel 5
    if ($LASTEXITCODE) { throw 'Compilation failed.' }
    if ($Test -or $Package) {
        & ctest.exe --test-dir build --output-on-failure --no-tests=error
        if ($LASTEXITCODE) { throw 'Tests failed.' }
    }
    if ($Package) {
        $version=(Get-Item -LiteralPath 'build/Mochi.exe').VersionInfo.FileVersion
        $manifest="dist/feed-$version.json"
        $baseName="Mochi-$version-Windows-x64"
        if ($SigningKeyFile -and (Test-Path -LiteralPath $manifest)) {
            throw 'Refusing to overwrite an existing release manifest.'
        }
        $dir=New-Item -ItemType Directory -Force -Path 'dist'
        Copy-Item -LiteralPath 'build/Mochi.exe' -Destination $dir
        Copy-Item -LiteralPath LICENSE -Destination "$dir/LICENSE.txt"
        Copy-Item -LiteralPath third_party/nlohmann/LICENSE.MIT -Destination "$dir/JSON-LICENSE.txt"
        Copy-Item -LiteralPath docs/zh-CN.md -Destination "$dir/README.zh-CN.md"
        Copy-Item -LiteralPath docs/en-US.md -Destination "$dir/README.en-US.md"
        $files = @("$dir/Mochi.exe","$dir/LICENSE.txt","$dir/JSON-LICENSE.txt","$dir/README.zh-CN.md","$dir/README.en-US.md")
        Compress-Archive -LiteralPath $files -DestinationPath "$dir/$baseName.zip" -Force
        if ($SigningKeyFile) {
            # Preserve the stable filename used by hooks inside the ZIP.
            Copy-Item -LiteralPath "$dir/Mochi.exe" -Destination "$dir/$baseName.exe"
            $url="https://github.com/saideao/Mochi/releases/download/v$version/$baseName.exe"
            $release = & .\tools\New-UpdateFeed.ps1 -KeyFile $SigningKeyFile -Exe "$dir/$baseName.exe" -Url $url -OutFile $manifest
            $keyLine=Select-String -LiteralPath build/generated/release.h -Pattern '^#define MOCHI_UPDATE_KEY "([a-f0-9]{128})"$'
            if (!$keyLine -or $release.PublicKey -cne $keyLine.Matches[0].Groups[1].Value) {
                throw 'Signing key does not match the built application.'
            }
            & .\build\feed_test.exe --verify $release.OutFile $release.PublicKey "$dir/Mochi.exe"
            if ($LASTEXITCODE) { throw 'Manifest verification failed.' }
        }
        Get-FileHash -LiteralPath "$dir/$baseName.zip",'dist/Mochi.exe' | Format-Table Hash,Path -AutoSize
    }
} finally { Pop-Location }
