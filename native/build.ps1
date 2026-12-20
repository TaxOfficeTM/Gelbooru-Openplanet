# Builds gbvideo.dll (+ the gbv_test command-line test) and copies the DLL into the
# Openplanet plugin folder.
#   .\build.ps1                      build Release and install the DLL
#   .\build.ps1 -Test video.mp4      also run gbv_test on a file
# Needs VS 2022 Build Tools (C++), CMake, and vcpkg with
#   vcpkg install "ffmpeg[avcodec,avformat,swscale,swresample,dav1d]:x64-windows-static-md"
param(
    [string]$Vcpkg = $(if ($env:VCPKG_ROOT) { $env:VCPKG_ROOT } else { 'C:\vcpkg' }),
    [string]$PluginDir = (Join-Path $env:USERPROFILE 'OpenplanetNext\Plugins\Gelbooru-Openplanet'),
    [string]$Test = ''
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$build = Join-Path $here 'build'

cmake -S $here -B $build -G 'Visual Studio 17 2022' -A x64 `
    "-DCMAKE_TOOLCHAIN_FILE=$Vcpkg\scripts\buildsystems\vcpkg.cmake" `
    -DVCPKG_TARGET_TRIPLET=x64-windows-static-md
if ($LASTEXITCODE -ne 0) { throw 'CMake configure failed' }
cmake --build $build --config Release
if ($LASTEXITCODE -ne 0) { throw 'Build failed' }

$dll = Join-Path $build 'Release\gbvideo.dll'
if (Test-Path $PluginDir) {
    try {
        Copy-Item $dll $PluginDir -Force
        Write-Host "Installed gbvideo.dll to $PluginDir - reload the plugin in Openplanet."
    } catch {
        Write-Warning "Couldn't replace gbvideo.dll in $PluginDir (the game probably has it loaded). Unload the plugin or close the game, then run this again."
    }
} else {
    Write-Warning "Plugin folder $PluginDir not found; the DLL is at $dll"
}

if ($Test -ne '') {
    & (Join-Path $build 'Release\gbv_test.exe') $Test
    if ($LASTEXITCODE -ne 0) { throw 'gbv_test failed' }
}
