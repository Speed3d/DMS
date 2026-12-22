<#
.SYNOPSIS
    13-build-decrypt-tool.ps1 - يُشغَّل على [ 💻 حاسبة التطوير ]: يبني أداة فكّ النسخ المشفّرة ملفاً واحداً (ADR-072).
.DESCRIPTION
    DMS-Decrypt.exe يعمل على أيّ ويندوز 64 بت بلا تثبيت ولا إنترنت ولا النظام نفسه.
    المرحلة 01 تشغّله وتضع الأداة داخل حزمة الخادم (api\tools)، فينسخها النظام بجوار كل نسخة فلاش.
#>
param([string]$OutputDir = "D:\DMS_Deploy", [string]$Backend = "$PSScriptRoot\..\..\backend")
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
New-Item -ItemType Directory -Force $OutputDir | Out-Null
$tmp = Join-Path $env:TEMP "dms-decrypt-$([guid]::NewGuid().ToString('N'))"
try {
    dotnet publish "$Backend\Dms.BackupTool\Dms.BackupTool.csproj" -c Release -r win-x64 --self-contained true -o $tmp -nologo -v q `
        -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=none
    if ($LASTEXITCODE -ne 0) { throw "فشل بناء الأداة." }
    Copy-Item "$tmp\DMS-Decrypt.exe" "$OutputDir\DMS-Decrypt.exe" -Force
} finally { if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp } }
$f = Get-Item "$OutputDir\DMS-Decrypt.exe"
Write-Host "✔ $($f.FullName) ($([math]::Round($f.Length/1MB)) MB)" -ForegroundColor Green
