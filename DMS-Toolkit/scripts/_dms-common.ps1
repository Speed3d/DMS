# ما تشترك فيه مراحل التثبيت والتحديث (ADR-073) — يُحمَّل بـ: . "$PSScriptRoot\_dms-common.ps1"
# 🔑 المنفذ واسم القاعدة يُقرآن ممّا يعمل فعلاً، لا يُكتبان في كل سكربت.

# إعداد الإنتاج: القاعدة وبيانات الاتصال ومنفذ الخادم — أو $null إن لم يكن النظام مثبَّتاً.
function Get-DmsConfig([string]$Root = 'C:\DMS') {
    $file = "$Root\api\appsettings.Production.json"
    if (-not (Test-Path $file)) { return $null }
    $cfg = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    # مكتبة PowerShell أقدم من مكتبة الخادم وترفض كلماتٍ يعرفها ⟵ نأخذ الاسم والخادم وبيانات الدخول وحدها.
    $sql = New-Object System.Data.SqlClient.SqlConnectionStringBuilder; $db = ''
    foreach ($part in "$($cfg.ConnectionStrings.Default)".Split(';')) {
        $k, $v = $part.Split('=', 2); if (-not $v) { continue }
        switch -Regex ($k.Trim()) {
            '^(Server|Data Source)$'       { $sql['Data Source'] = $v.Trim() }
            '^(Database|Initial Catalog)$' { $db = $v.Trim() }
            '^(User Id|UID|User)$'         { $sql['User ID'] = $v.Trim() }
            '^(Password|PWD)$'             { $sql['Password'] = $v }
        }
    }
    if (-not $sql['User ID']) { $sql['Integrated Security'] = $true }
    $sql['Initial Catalog'] = 'master'; $sql['TrustServerCertificate'] = $true
    $port = 5080
    foreach ($u in "$($cfg.Urls)".Split(';')) { $uri = $null; if ([Uri]::TryCreate($u.Trim(), [UriKind]::Absolute, [ref]$uri)) { $port = $uri.Port; break } }
    [pscustomobject]@{ Database = $db; Server = "$($sql['Data Source'])"; Master = $sql.ConnectionString; ApiPort = $port; Domain = "$($cfg.QrSigning.PublicBaseUrl)" -replace '^https?://', '' -replace '/.*$', ''; Raw = $cfg }
}

function Get-DmsApiPort([string]$Root = 'C:\DMS') { $c = Get-DmsConfig $Root; if ($c) { $c.ApiPort } else { 5080 } }

# منفذ الموقع كما هو في IIS الآن.
function Get-DmsWebPort {
    try {
        Import-Module WebAdministration -ErrorAction Stop
        $b = @(Get-WebBinding -Name 'DmsApp' -Protocol 'http')[0]
        if ($b) { return [int]$b.bindingInformation.Split(':')[-2] }
    } catch { }
    return 80
}

function Test-DmsPortFree([int]$Port) { -not (Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue) }

# أوّل منفذٍ حرّ بدءاً من المطلوب.
function Get-DmsFreePort([int]$Wanted, [int[]]$Avoid = @()) {
    for ($p = $Wanted; $p -lt $Wanted + 200; $p++) { if ($Avoid -notcontains $p -and (Test-DmsPortFree $p)) { return $p } }
    return $Wanted
}

function Invoke-DmsSql([string]$ConnectionString, [string]$Sql, [hashtable]$With = @{}, [switch]$Scalar) {
    $cn = New-Object System.Data.SqlClient.SqlConnection $ConnectionString
    $cn.Open()
    try {
        $cm = $cn.CreateCommand(); $cm.CommandTimeout = 1800; $cm.CommandText = $Sql
        foreach ($k in $With.Keys) { [void]$cm.Parameters.AddWithValue("@$k", $With[$k]) }
        if ($Scalar) { return $cm.ExecuteScalar() }
        [void]$cm.ExecuteNonQuery()
    } finally { $cn.Close() }
}
# خدمة SQL Server: التي يستعملها النظام المثبَّت، وإلا المطلوبة إن وُجدت، وإلا التي تعمل.
# 🔴 كانت كلُّ مرحلةٍ تأخذ أوّل ما تجد: على جهازٍ بنسختين تُنشأ القاعدة في واحدةٍ ويُبحث عنها في الأخرى (كشفته بروفة Setup).
function Get-DmsSqlService([string]$Server = '') {
    if (-not $Server) { $c = Get-DmsConfig; if ($c) { $Server = $c.Server } }
    $all = @(Get-Service | Where-Object { $_.Name -eq 'MSSQLSERVER' -or $_.Name -like 'MSSQL$*' })
    if ($Server) {
        $name = if ($Server -match '\\(.+)$') { 'MSSQL$' + $Matches[1] } else { 'MSSQLSERVER' }
        $hit = $all | Where-Object { $_.Name -eq $name } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    $all | Sort-Object { $_.Status -ne 'Running' } | Select-Object -First 1
}
function Get-DmsSqlServer($Service) { if (-not $Service -or $Service.Name -eq 'MSSQLSERVER') { '.' } else { '.\' + $Service.Name.Split('$')[1] } }

function Format-DmsName([string]$Name) { '[' + $Name.Replace(']', ']]') + ']' }

# «عدد المهاجرات/آخرُها» — لمعرفة هل غيّرت النسخة الجديدة القاعدة.
function Get-DmsSchema([string]$Master, [string]$Database) {
    try { "$(Invoke-DmsSql $Master "SELECT CONCAT(COUNT(*), '/', MAX(MigrationId)) FROM $(Format-DmsName $Database).dbo.__EFMigrationsHistory" -Scalar)" } catch { '' }
}

function Restore-DmsDatabase([string]$Master, [string]$Database, [string]$BakFile) {
    $n = Format-DmsName $Database
    [System.Data.SqlClient.SqlConnection]::ClearAllPools()
    Invoke-DmsSql $Master "ALTER DATABASE $n SET SINGLE_USER WITH ROLLBACK IMMEDIATE; RESTORE DATABASE $n FROM DISK = @f WITH REPLACE, CHECKSUM; ALTER DATABASE $n SET MULTI_USER;" @{ f = $BakFile }
}

function Get-DmsVersion([string]$Dll) {
    if (-not (Test-Path $Dll)) { return "غير معروف" }
    $v = (Get-Item $Dll).VersionInfo.ProductVersion
    if ([string]::IsNullOrWhiteSpace($v)) { return "غير معروف" }
    $parts = $v.Split('+')
    if ($parts.Count -gt 1) { return "$($parts[0]) (commit $($parts[1].Substring(0, [Math]::Min(7, $parts[1].Length))))" }
    return $v
}

# إطار ‎.NET الذي تطلبه الحزمة (ADR-066): يُقرأ منها، ويُثبَّت إن وُجد مثبّته موقّعاً من Microsoft. $true = موجود.
# الإطاران معاً: مثبّتُ «ASP.NET Core Runtime» وحده لا يحمل ‎.NET Runtime. وx64 وحده.
function Install-DmsRuntime([string]$ApiZip, [string[]]$SearchDirs) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($ApiZip)
    try {
        $entry = $zip.Entries | Where-Object { $_.FullName -match '(^|[\\/])Dms\.Api\.runtimeconfig\.json$' } | Select-Object -First 1
        if (-not $entry) { Write-Host "🔴 الحزمة بلا Dms.Api.runtimeconfig.json — ليست حزمة نشرٍ سليمة." -ForegroundColor Red; return $false }
        $rd = New-Object IO.StreamReader($entry.Open()); $rc = ($rd.ReadToEnd() | ConvertFrom-Json).runtimeOptions; $rd.Dispose()
    } finally { $zip.Dispose() }
    $need = [version](@(@($rc.frameworks) + @($rc.framework) | Where-Object { $_ -and $_.name -eq 'Microsoft.AspNetCore.App' })[0].version)
    $have = {
        foreach ($fw in 'Microsoft.NETCore.App', 'Microsoft.AspNetCore.App') {
            $ok = @(Get-ChildItem "C:\Program Files\dotnet\shared\$fw" -Directory -ErrorAction SilentlyContinue |
                Where-Object { $v = $null; [version]::TryParse($_.Name, [ref]$v) -and $v.Major -eq $need.Major -and $v -ge $need })
            if (-not $ok.Count) { return $false }
        }
        $true
    }
    if (-not (& $have)) {
        Write-Host "  ⚠️ النظام يحتاج ‎.NET $($need.Major) (x64) وهو غير مثبَّت كاملاً على هذا الجهاز." -ForegroundColor Yellow
        $exe = Get-ChildItem -Path ($SearchDirs | Where-Object { $_ -and (Test-Path $_) }) -Filter "dotnet-hosting-$($need.Major).*-win.exe" -File -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending | Select-Object -First 1
        if ($exe) {
            $sig = Get-AuthenticodeSignature $exe.FullName
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
                Write-Host "🔴 $($exe.Name) ليس موقّعاً من Microsoft — لن يُشغَّل." -ForegroundColor Red; return $false
            }
            Write-Host "  - تثبيت $($exe.Name) (موقّع من Microsoft)..." -ForegroundColor Gray
            $p = Start-Process $exe.FullName -ArgumentList '/install', '/quiet', '/norestart' -PassThru -Wait
            Write-Host "  - انتهى المثبّت برمز $($p.ExitCode) (‎0 أو 3010 = نجح)." -ForegroundColor Gray
        }
        if (-not (& $have)) {
            Write-Host "🔴 ‎.NET $($need.Major) غير موجود. نزّل «ASP.NET Core Runtime $($need.Major)» ← Windows ← **Hosting Bundle** (الاسم يبدأ بـ dotnet-hosting):" -ForegroundColor Red
            Write-Host "      https://dotnet.microsoft.com/download/dotnet/$($need.Major).0" -ForegroundColor Cyan
            Write-Host "   وضعه بجوار ملفّ التثبيت ثم أعد المحاولة. (لا «x64 Installer» وحده: بلا ‎.NET Runtime.)" -ForegroundColor Yellow
            return $false
        }
    }
    Write-Host "  ✔ إطار ASP.NET Core $($need.Major) موجود (المطلوب $need فأحدث)." -ForegroundColor Green
    return $true
}

# 🔴 خدمة Cloudflared واحدةٌ لكل جهاز بملفٍّ واحد: كانت المرحلة 07 تكتبه من جديد فيسقط أيُّ دومينٍ آخر عليه.
#    هنا تُستبدل قواعد دوميننا وحدها، ويبقى ما عداها ونفقُه كما هو.
function Merge-DmsIngress([string]$Existing, [string]$TunnelId, [string]$CredentialsFile, [string]$Domain, [int]$ApiPort, [int]$WebPort) {
    $ours = @("  - hostname: $Domain", "    path: `"^/(api|v)(/|`$)`"", "    service: http://localhost:$ApiPort", "",
              "  - hostname: $Domain", "    service: http://localhost:$WebPort", "")
    $head = @(); $others = @()
    if ($Existing) {
        $lines = $Existing -replace "`r", '' -split "`n"; $in = $false; $block = $null; $blocks = @()
        foreach ($l in $lines) {
            if ($l -match '^ingress:\s*$') { $in = $true; continue }
            if ($in -and $l -match '^\S' -and $l -notmatch '^(-|#)') { $in = $false; if ($block) { $blocks += , $block; $block = $null } }
            if (-not $in) { if ($l.Trim()) { $head += $l }; continue }
            if ($l -match '^\s*-\s') { if ($block) { $blocks += , $block }; $block = @($l) }
            elseif ($block -and $l.Trim()) { $block += $l }
        }
        if ($block) { $blocks += , $block }
        foreach ($b in $blocks) {
            if (($b -join "`n") -notmatch 'hostname:\s*["'']?([^"''\s]+)') { continue }        # القاعدة الأخيرة العامّة — نكتبها نحن
            if ($Matches[1] -ne $Domain) { $others += $b + '' }
        }
    }
    if (-not ($head -match '^tunnel:')) { $head = @("tunnel: $TunnelId", "credentials-file: $CredentialsFile") }
    (($head + '' + 'ingress:' + $ours + $others + '  - service: http_status:404') -join "`r`n") + "`r`n"
}
