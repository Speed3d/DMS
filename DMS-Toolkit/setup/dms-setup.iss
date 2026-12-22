; برنامج التثبيت والتحديث لنظام DMS (ADR-073). تبنيه المرحلة 16 — لا يُبنى يدوياً.
; المعالج واجهةٌ فقط: كلُّ العمل في scripts\dms-setup.ps1 (والمراحل المجرَّبة تحته).
#ifndef AppVersion
  #error مرّر /DAppVersion و/DPackageDir و/DScriptsDir و/DOutDir
#endif
#ifndef Domain
  #define Domain "dms.denland.net"
#endif
#ifndef Privileges
  #define Privileges "admin"
#endif
#ifndef SetupRoot
  #define SetupRoot "C:\DMS\setup"
#endif

[Setup]
AppId={{7E0B6E51-5D0C-4E0C-9A55-0D4D5A1C0730}
AppName=نظام إدارة الوثائق DMS
AppVersion={#AppVersion}
AppPublisher=DEN LAND
DefaultDirName={#SetupRoot}
; صفحة الترحيب تقول أتحديثٌ هذا أم تثبيت — وInno يُخفيها افتراضاً.
DisableWelcomePage=no
DisableDirPage=yes
DisableProgramGroupPage=yes
DefaultGroupName=DMS
OutputDir={#OutDir}
OutputBaseFilename=DMS-Setup-{#AppVersion}
PrivilegesRequired={#Privileges}
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
Compression=lzma2/fast
SolidCompression=no
WizardStyle=modern
UninstallDisplayName=نظام إدارة الوثائق DMS
VersionInfoVersion={#AppVersion}

[Languages]
Name: "ar"; MessagesFile: "compiler:Languages\Arabic.isl"

[Files]
Source: "{#ScriptsDir}\_dms-common.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\dms-setup.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\02-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\04-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\05-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\06-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\07-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\08-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\09-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\10-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\11-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\12-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#ScriptsDir}\15-*.ps1"; DestDir: "{app}"; Flags: ignoreversion
; ويُستخرجان أيضاً قبل النسخ: الفحص يسبق صفحات المعالج.
Source: "{#ScriptsDir}\_dms-common.ps1"; Flags: dontcopy
Source: "{#ScriptsDir}\dms-setup.ps1"; Flags: dontcopy
Source: "{#PackageDir}\dms-api.zip"; DestDir: "{tmp}"; Flags: nocompression deleteafterinstall
Source: "{#PackageDir}\dms-app.zip"; DestDir: "{tmp}"; Flags: nocompression deleteafterinstall
Source: "{#PackageDir}\dotnet-hosting-10*-win.exe"; DestDir: "{tmp}"; Flags: nocompression deleteafterinstall skipifsourcedoesntexist

; يطلبان صلاحية المدير بنفسيهما — الاختصار العاديّ يعمل بلا صلاحية فيفشل.
[Icons]
Name: "{group}\DMS — ربط الدومين"; Filename: "powershell.exe"; Parameters: "-NoProfile -WindowStyle Hidden -Command ""Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File {app}\07-trial-tunnel-setup.ps1'"""
Name: "{group}\DMS — الدخول من شبكة المكتب"; Filename: "powershell.exe"; Parameters: "-NoProfile -WindowStyle Hidden -Command ""Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile -ExecutionPolicy Bypass -NoExit -File {app}\15-lan-access.ps1 -Action On'"""

[UninstallRun]
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\dms-setup.ps1"" -Mode Uninstall"; Flags: runhidden waituntilterminated; RunOnceId: "DmsUninstall"

[UninstallDelete]
Type: filesandordirs; Name: "{app}\logs"

[Code]
var
  Installed, Kept, TunnelExists, Failed, Done: Boolean;
  CurrentVersion, SqlState, AdminUser, AdminPass, FirstError: String;
  Options: TInputQueryWizardPage;
  TunnelPage: TInputOptionWizardPage;
  LogMemo: TNewMemo;
  Defaults: array[0..2] of String;

function Value(const Lines: TArrayOfString; const Key: String): String;
var I: Integer;
begin
  Result := '';
  for I := 0 to GetArrayLength(Lines) - 1 do
    if Copy(Lines[I], 1, Length(Key) + 1) = Key + '=' then
      Result := Trim(Copy(Lines[I], Length(Key) + 2, MaxInt));
end;

function InitializeSetup: Boolean;
var Code: Integer; Output: TExecOutput;
begin
  ExtractTemporaryFile('_dms-common.ps1');
  ExtractTemporaryFile('dms-setup.ps1');
  Result := ExecAndCaptureOutput('powershell.exe', '-NoProfile -ExecutionPolicy Bypass -File "' + ExpandConstant('{tmp}\dms-setup.ps1') + '" -Mode Check',
    '', SW_HIDE, ewWaitUntilTerminated, Code, Output) and (Code = 0);
  if not Result then begin
    SuppressibleMsgBox('تعذّر فحص هذا الجهاز. لم يتغيّر شيء.', mbCriticalError, MB_OK, IDOK);
    exit;
  end;
  Installed := Value(Output.StdOut, 'INSTALLED') = '1';
  Kept := Value(Output.StdOut, 'KEPT') = '1';
  TunnelExists := Value(Output.StdOut, 'TUNNEL') = '1';
  CurrentVersion := Value(Output.StdOut, 'CURRENT');
  SqlState := Value(Output.StdOut, 'SQL');
  Defaults[0] := Value(Output.StdOut, 'WEBPORT');
  Defaults[1] := Value(Output.StdOut, 'APIPORT');
  Defaults[2] := 'DmsDb';
  if not Installed and (SqlState = '') then begin
    SuppressibleMsgBox('يلزم SQL Server على هذا الجهاز أوّلاً.' + #13#10#13#10 + 'ثبّت «SQL Server 2022 Express» (خيار Basic) من موقع Microsoft، ثم أعد تشغيل هذا الملفّ. لم يتغيّر شيء.', mbError, MB_OK, IDOK);
    Result := False;
  end;
end;

procedure InitializeWizard;
begin
  if Installed then
    WizardForm.WelcomeLabel2.Caption := 'النظام مثبَّتٌ على هذا الجهاز بالإصدار ' + CurrentVersion + '.' + #13#10#13#10 +
      'سيُحدَّث إلى {#AppVersion}: تُؤخذ نسخةٌ من الملفات وقاعدة البيانات أوّلاً، وإن فشل شيءٌ عاد كما كان وحده.' + #13#10#13#10 + 'يتوقّف النظام دقيقةً أو دقيقتين. اختر وقتاً بلا موظفين.'
  else if Kept then
    WizardForm.WelcomeLabel2.Caption := 'وُجدت بيانات تثبيتٍ سابق على هذا الجهاز.' + #13#10#13#10 + 'سيُعاد التثبيت ({#AppVersion}) بالبيانات والمستخدمين ومفاتيح الختم نفسها.'
  else
    WizardForm.WelcomeLabel2.Caption := 'سيُثبَّت النظام (الإصدار {#AppVersion}) على هذا الجهاز ليعمل على https://{#Domain}.' + #13#10#13#10 + 'الترقيم يبدأ من ١ وقاعدة البيانات فارغة.';
  WizardForm.WelcomeLabel2.AutoSize := True;

  Options := CreateInputQueryPage(wpWelcome, 'المنافذ وقاعدة البيانات', 'القيم المقترحة حرّةٌ على هذا الجهاز — غيّرها إن احتجت.', '');
  Options.Add('منفذ الموقع (المعتاد 80):', False);
  Options.Add('منفذ الخادم (المعتاد 5080):', False);
  Options.Add('اسم قاعدة البيانات:', False);
  Options.Values[0] := Defaults[0]; Options.Values[1] := Defaults[1]; Options.Values[2] := Defaults[2];

  TunnelPage := CreateInputOptionPage(Options.ID, 'ربط الدومين', 'https://{#Domain}',
    'يفتح المتصفّح لتسجيل الدخول إلى Cloudflare واختيار الدومين.' + #13#10 + '⚠️ إن كان الدومين يعمل الآن على جهازٍ آخر فسينتقل إلى هذا الجهاز.', False, False);
  TunnelPage.Add('اربط الدومين الآن');
  TunnelPage.Values[0] := False;

  LogMemo := TNewMemo.Create(WizardForm);
  LogMemo.Parent := WizardForm.InstallingPage;
  LogMemo.SetBounds(0, WizardForm.ProgressGauge.Top + WizardForm.ProgressGauge.Height + ScaleY(12), WizardForm.InstallingPage.Width,
    WizardForm.InstallingPage.Height - WizardForm.ProgressGauge.Top - WizardForm.ProgressGauge.Height - ScaleY(12));
  LogMemo.ReadOnly := True;
  LogMemo.ScrollBars := ssVertical;
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  // المحدَّث والمُعاد: قيمه معروفة. ومنفذ الموقع يبقى يُسأل عنه عند الإعادة لأن موقعه أُزيل.
  Result := (Installed and ((PageID = Options.ID) or (PageID = TunnelPage.ID))) or (Kept and (PageID = Options.ID));
end;

function IsPort(const S: String): Boolean;
var N: Longint;
begin
  N := StrToIntDef(Trim(S), 0);
  Result := (N > 0) and (N < 65536);
end;

function IsName(const S: String): Boolean;
var I: Integer;
begin
  Result := (Length(S) > 0) and (Length(S) <= 60);
  for I := 1 to Length(S) do
    if Pos(Uppercase(S[I]), 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_') = 0 then Result := False;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if CurPageID <> Options.ID then exit;
  Result := IsPort(Options.Values[0]) and IsPort(Options.Values[1]) and (Trim(Options.Values[0]) <> Trim(Options.Values[1])) and IsName(Trim(Options.Values[2]));
  if not Result then
    SuppressibleMsgBox('المنفذان رقمان مختلفان بين 1 و65535، واسم القاعدة أحرفٌ إنجليزية وأرقام فقط.', mbError, MB_OK, IDOK);
end;

procedure OnLine(const S: String; const Error, FirstLine: Boolean);
begin
  if Copy(S, 1, 10) = 'ADMINUSER=' then AdminUser := Copy(S, 11, MaxInt)
  else if Copy(S, 1, 10) = 'ADMINPASS=' then AdminPass := Copy(S, 11, MaxInt)
  else begin
    if (FirstError = '') and (Pos('🔴', S) > 0) then FirstError := Trim(S);
    LogMemo.Lines.Add(S);
    if Pos('──', S) = 1 then WizardForm.StatusLabel.Caption := S;
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var Args: String; Code: Integer; Mode: String;
begin
  if CurStep <> ssPostInstall then exit;
  if Installed then Mode := 'Update' else Mode := 'Install';
  Args := '-NoProfile -ExecutionPolicy Bypass -File "' + ExpandConstant('{app}\dms-setup.ps1') + '" -Mode ' + Mode +
    ' -PackageDir "' + ExpandConstant('{tmp}') + '" -SearchDir "' + AddBackslash(ExpandConstant('{src}')) + '." -Domain {#Domain}';
  if not Installed then begin
    Args := Args + ' -WebPort ' + Trim(Options.Values[0]) + ' -ApiPort ' + Trim(Options.Values[1]) + ' -DbName ' + Trim(Options.Values[2]);
    if not TunnelPage.Values[0] then Args := Args + ' -SkipTunnel';
  end;
  WizardForm.StatusLabel.Caption := 'جارٍ العمل — لا تُغلق النافذة ولا تُطفئ الجهاز.';
  WizardForm.FilenameLabel.Caption := '';
  WizardForm.ProgressGauge.Style := npbstMarquee;
  Failed := not ExecAndLogOutput('powershell.exe', Args, '', SW_HIDE, ewWaitUntilTerminated, Code, @OnLine) or (Code <> 0);
  WizardForm.ProgressGauge.Style := npbstNormal;
  Done := True;
  if Failed then
    SuppressibleMsgBox('لم يكتمل العمل.' + #13#10#13#10 + FirstError + #13#10#13#10 + 'السجلّ في {#SetupRoot}\logs — أرسله للمراجعة قبل إعادة المحاولة.', mbCriticalError, MB_OK, IDOK);
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID <> wpFinished) or not Done then exit;
  if Failed then begin
    WizardForm.FinishedHeadingLabel.Caption := 'لم يكتمل العمل';
    WizardForm.FinishedLabel.Caption := FirstError + #13#10#13#10 + 'السجلّ في {#SetupRoot}\logs';
  end else if AdminPass <> '' then
    WizardForm.FinishedLabel.Caption := 'اكتمل التثبيت. اكتب هذه الآن — لن تظهر ثانيةً، والنظام يطلب تغييرها عند أوّل دخول:' + #13#10#13#10 +
      'المستخدم: ' + AdminUser + #13#10 + 'كلمة المرور: ' + AdminPass + #13#10#13#10 + 'ثم أعد تشغيل الجهاز وافتح https://{#Domain} من جهازٍ آخر.'
  else
    WizardForm.FinishedLabel.Caption := 'اكتمل العمل. الإصدار الآن {#AppVersion}.' + #13#10#13#10 + 'أعد تشغيل الجهاز، ثم افتح https://{#Domain} من جهازٍ آخر.';
end;

function GetCustomSetupExitCode: Integer;
begin
  if Failed then Result := 10 else Result := 0;
end;
