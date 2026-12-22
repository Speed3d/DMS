<#
.SYNOPSIS
    16-build-setup.ps1 - يُشغَّل على [ 💻 حاسبة التطوير ] بعد المرحلة 01: يصنع DMS-Setup-<الإصدار>.exe (ADR-073).
.DESCRIPTION
    ملفٌّ واحد للتثبيت من الصفر وللتحديث. ومثبّت ‎.NET يدخل فيه إن وُجد في مجلد النشر (dotnet-hosting-10*-win.exe) —
    وإلا فضعه بجوار الملفّ على السيرفر.
#>
param([string]$OutputDir = "D:\DMS-نشر", [string]$Domain = 'dms.denland.net')
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
. "$PSScriptRoot\_dms-common.ps1"
$iscc = @("${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { Write-Host '🔴 Inno Setup 6 غير مثبَّت: https://jrsoftware.org/isdl.php' -ForegroundColor Red; exit 1 }
foreach ($z in 'dms-api.zip', 'dms-app.zip') { if (-not (Test-Path "$OutputDir\$z")) { Write-Host "🔴 $z غير موجود — شغّل المرحلة 01 أوّلاً." -ForegroundColor Red; exit 1 } }
# الإصدار من الحزمة نفسها لا من ملف VERSION: فلا يحمل المثبّت رقماً غير الذي بداخله.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead("$OutputDir\dms-api.zip"); $dll = Join-Path $env:TEMP "dms-$([guid]::NewGuid().ToString('N')).dll"
try { [IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry('Dms.Api.dll'), $dll); $version = (Get-DmsVersion $dll).Split(' ')[0] } finally { $zip.Dispose(); Remove-Item $dll -ErrorAction SilentlyContinue }
if (@(Get-ChildItem $OutputDir -Filter 'dotnet-hosting-10*-win.exe').Count -eq 0) { Write-Host '⚠️ بلا مثبّت ‎.NET بداخله — يلزم وضعه بجوار الملفّ إن لم يكن ‎.NET 10 على السيرفر.' -ForegroundColor Yellow }
& $iscc /Q "/DAppVersion=$version" "/DPackageDir=$OutputDir" "/DScriptsDir=$PSScriptRoot" "/DOutDir=$OutputDir" "/DDomain=$Domain" "$PSScriptRoot\..\setup\dms-setup.iss"
if ($LASTEXITCODE -ne 0) { Write-Host '🔴 فشل بناء برنامج التثبيت.' -ForegroundColor Red; exit 1 }
$f = Get-Item "$OutputDir\DMS-Setup-$version.exe"
Write-Host "✔ $($f.FullName) ($([math]::Round($f.Length/1MB)) ميغابايت) — انسخه وحده إلى الفلاش." -ForegroundColor Green
