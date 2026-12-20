# Builds the spike DLL and installs the spike test plugin into Openplanet.
# Needs Visual Studio 2022 Build Tools (C++ workload) and CMake.
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$build = Join-Path $here 'build'
$target = Join-Path $env:USERPROFILE 'OpenplanetNext\Plugins\GelbooruVideoSpike'

cmake -S $here -B $build -G 'Visual Studio 17 2022' -A x64
if ($LASTEXITCODE -ne 0) { throw 'CMake configure failed' }
cmake --build $build --config Release
if ($LASTEXITCODE -ne 0) { throw 'Build failed' }

New-Item -ItemType Directory -Force $target | Out-Null
Copy-Item (Join-Path $here 'plugin\info.toml') $target -Force
# Stored as .as.src so Openplanet doesn't compile it into the main plugin
Copy-Item (Join-Path $here 'plugin\spike_main.as.src') (Join-Path $target 'main.as') -Force
Copy-Item (Join-Path $build 'Release\gbvideo_spike.dll') $target -Force
Write-Host "Installed to $target - reload plugins in Openplanet (or restart the game)."
