<#
.SYNOPSIS
    14-stamp-web-build.ps1 - يضع رقم البناء في عنوانَي ملفَي الواجهة الثابتين (ADR-073). تناديه المرحلة 01.
.DESCRIPTION
    🔴 لماذا؟ main.dart.js وflutter_bootstrap.js باسمين لا يتغيّران، وCloudflare يسمح للمتصفّح بحفظهما 4 ساعات مهما قال
       السيرفر ⟵ واجهةٌ قديمة تكلّم خادماً جديداً بعد كل تحديث (وقع على السيرفر 2026-12-23).
    العنوان بعده «main.dart.js?v=<البناء>» جديدٌ في كل نسخة، وindex.html لا يُحفظ أصلاً — فلا حاجة إلى Ctrl+F5.
#>
param([Parameter(Mandatory)][string]$WebDir, [Parameter(Mandatory)][ValidatePattern('^[0-9A-Za-z.]+$')][string]$Build)
$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding $false
function Set-Stamp([string]$File, [string]$Pattern, [string]$Replacement) {
    $path = Join-Path $WebDir $File
    $text = [IO.File]::ReadAllText($path)
    $n = [regex]::Matches($text, $Pattern).Count
    # مطابقةٌ واحدة بالضبط: إن غيّر Flutter الصيغة يفشل البناء هنا بدل أن يخرج بلا رقمٍ بصمت.
    if ($n -ne 1) { throw "$File — وُجد $n موضعاً لرقم البناء والمتوقّع واحد. تغيّرت صيغة Flutter؟" }
    [IO.File]::WriteAllText($path, [regex]::Replace($text, $Pattern, $Replacement), $utf8)
}
Set-Stamp 'index.html' 'src="flutter_bootstrap\.js(\?v=[^"]*)?"' "src=`"flutter_bootstrap.js?v=$Build`""
Set-Stamp 'flutter_bootstrap.js' '"mainJsPath":"main\.dart\.js(\?v=[^"]*)?"' "`"mainJsPath`":`"main.dart.js?v=$Build`""
Write-Host "✔ رقم البناء $Build في عنوانَي ملفَي الواجهة." -ForegroundColor Green
