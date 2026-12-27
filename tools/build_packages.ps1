$ErrorActionPreference = "Stop"
$RootDir = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
python (Join-Path $RootDir "tools\build_repo.py")
if ($LASTEXITCODE -ne 0) { throw "Package repo build failed" }
Get-Content (Join-Path $RootDir "build\repo\repo.txt")
