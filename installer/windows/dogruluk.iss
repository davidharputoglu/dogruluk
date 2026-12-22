; Doğruluk v0.1.2 — installeur Windows personnalisé (Inno Setup 6.3+)
; Éditeur : David HARPUTOGLU — aidé par IA — kasparof57@gmail.com
; Personnalisation : langue, dossier de destination, composants, port du serveur local.
; Les fichiers de langue .isl sont fournis dans le sous-dossier languages\ du dépôt.

#define MyAppName "Doğruluk"
#define MyAppVersion "0.1.2"
#define MyAppPublisher "David HARPUTOGLU"
#define MyAppURL "https://github.com/davidharputoglu/dogruluk"

[Setup]
AppId={{8F3C2A54-7B1E-4D2A-9C63-5E0A1B7D4F21}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}
AppUpdatesURL={#MyAppURL}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputBaseFilename=dogruluk-{#MyAppVersion}-setup
OutputDir=Output
Compression=lzma2/max
SolidCompression=yes
ArchitecturesAllowed=x64compatible arm64
ArchitecturesInstallIn64BitMode=x64compatible arm64
WizardStyle=modern
LicenseFile=..\..\LICENSE
InfoBeforeFile=avant-installation.txt
DisableWelcomePage=no
CloseApplications=yes
RestartApplications=no
PrivilegesRequired=admin
PrivilegesRequiredOverridesAllowed=dialog
UninstallDisplayIcon={app}\installer\windows\dogruluk.ico
SetupIconFile=dogruluk.ico

; Langues demandées par l'éditeur : anglais, français, arabe, italien, espagnol,
; portugais + toutes les langues turciques (turc, azéri, kazakh, kirghize, ouzbek,
; turkmène, tatar, bachkir).
; Les fichiers incomplets/anciens sont précédés de Default.isl (texte anglais en secours).
[Languages]
Name: "english";      MessagesFile: "compiler:Default.isl"
Name: "french";       MessagesFile: "languages\French.isl"
Name: "arabic";       MessagesFile: "languages\Arabic.isl"
Name: "italian";      MessagesFile: "languages\Italian.isl"
Name: "spanish";      MessagesFile: "languages\Spanish.isl"
Name: "portuguese";   MessagesFile: "languages\Portuguese.isl"
Name: "turkish";      MessagesFile: "languages\Turkish.isl"
Name: "azerbaijani";  MessagesFile: "compiler:Default.isl,languages\Azerbaijani.isl"
Name: "kazakh";       MessagesFile: "compiler:Default.isl,languages\Kazakh.isl"
Name: "kyrgyz";       MessagesFile: "compiler:Default.isl,languages\Kyrgyz.isl"
Name: "uzbek";        MessagesFile: "languages\Uzbek.isl"
Name: "turkmen";      MessagesFile: "compiler:Default.isl,languages\Turkmen.isl"
Name: "tatar";        MessagesFile: "compiler:Default.isl,languages\Tatar.isl"
Name: "bashkir";      MessagesFile: "compiler:Default.isl,languages\Bashkir.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Components]
; Choix personnalisés : cochez/décochez selon vos besoins.
Name: "app";          Description: "Application Doğruluk (code + interface web)"; Flags: fixed; Types: full custom
Name: "app_samples";  Description: "Fichiers d'exemple (liste de prix, facture)"; Types: full
Name: "deps_venv";    Description: "Environnement Python dédié (.venv + dépendances)"; Types: full custom
Name: "deps_python";  Description: "Télécharger et installer Python 3.12 s'il est absent"; Types: full

[Files]
Source: "..\..\*"; DestDir: "{app}"; \
  Excludes: ".git\*,.github\*,.venv\*,tests\*,samples\*,*.pyc,__pycache__\*,installer\windows\Output\*,installer\windows\languages\*"; \
  Components: app; Flags: recursesubdirs ignoreversion
Source: "..\..\samples\*"; DestDir: "{app}\samples"; Components: app_samples; Flags: recursesubdirs ignoreversion
Source: "..\..\LICENSE"; DestDir: "{app}"; Components: app; Flags: ignoreversion
Source: "..\..\NOTICE"; DestDir: "{app}"; Components: app; Flags: ignoreversion
Source: "run_portable.bat"; DestDir: "{app}"; Components: app; Flags: ignoreversion
Source: "restart_silent.bat"; DestDir: "{app}"; Components: app; Flags: ignoreversion
Source: "dogruluk.ico"; DestDir: "{app}\installer\windows"; Components: app; Flags: ignoreversion

[Dirs]
Name: "{app}\data"; Components: app
Name: "{app}\exports"; Components: app

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\run_portable.bat"; \
  Comment: "Démarrer {#MyAppName} (ouvre http://localhost:8000)"; Components: app
Name: "{group}\{cm:UninstallProgram,{#MyAppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\run_portable.bat"; Tasks: desktopicon; Components: app

[Registry]
; Mémorise la langue choisie pour l'installeur → utilisée au premier lancement de l'app.
Root: HKCU; Subkey: "Software\{#MyAppName}"; ValueType: string; ValueName: "Language"; \
  ValueData: "{code:GetDetectedLanguageCode}"; Flags: uninsdeletekey

[Run]
Filename: "{app}\run_portable.bat"; \
  Description: "Lancer {#MyAppName} maintenant"; \
  Flags: nowait postinstall skipifsilent; Components: app
; Mise a jour silencieuse : redemarre le serveur sans ouvrir de fenetre ni de navigateur.
Filename: "{app}\restart_silent.bat"; \
  Flags: nowait skipifnotsilent; Components: app

[UninstallDelete]
Type: filesandordirs; Name: "{app}\.venv"
Type: files; Name: "{app}\port.txt"

[Code]
var
  PortPage: TInputQueryWizardPage;

function GetDetectedLanguageCode(Param: String): String;
begin
  case ActiveLanguage of
    'french':      Result := 'fr';
    'arabic':      Result := 'ar';
    'italian':     Result := 'it';
    'spanish':     Result := 'es';
    'portuguese':  Result := 'pt';
    'turkish':     Result := 'tr';
    'azerbaijani': Result := 'az';
    'kazakh':      Result := 'kk';
    'kyrgyz':      Result := 'ky';
    'uzbek':       Result := 'uz';
    'turkmen':     Result := 'tk';
    'tatar':       Result := 'tt';
    'bashkir':     Result := 'ba';
  else
    Result := 'en';
  end;
end;

function IsArm64(): Boolean;
begin
  Result := CompareText(GetEnv('PROCESSOR_ARCHITECTURE'), 'ARM64') = 0;
end;

function PythonFound(): Boolean;
var
  R: Integer;
begin
  Result := (Exec('cmd.exe', '/c where py', '', SW_HIDE, ewWaitUntilTerminated, R) and (R = 0)) or
            (Exec('cmd.exe', '/c where python', '', SW_HIDE, ewWaitUntilTerminated, R) and (R = 0));
end;

function OnDownloadProgress(const Url, FileName: String; const Progress, ProgressMax: Int64): Boolean;
begin
  Result := True;
end;

procedure InitializeWizard();
begin
  PortPage := CreateInputQueryPage(wpSelectTasks,
    'Paramètres du serveur', 'Port local de Doğruluk',
    'Le serveur répondra sur http://localhost:<port>. Gardez 8000 sauf si ce port est déjà utilisé.');
  PortPage.Add('Port :', False);
  PortPage.Values[0] := '8000';

  // Si Python est déjà présent, on décoche le téléchargement de Python.
  if PythonFound() then
    WizardSelectComponents('!deps_python');
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  P: Integer;
begin
  Result := True;
  if (PortPage <> nil) and (CurPageID = PortPage.ID) then begin
    P := StrToIntDef(Trim(PortPage.Values[0]), 0);
    if (P < 1) or (P > 65535) then begin
      MsgBox('Le port doit être un nombre entre 1 et 65535.', mbError, MB_OK);
      Result := False;
    end;
  end;
end;

procedure EnsurePython();
var
  Url, Dest: String;
  Size: Int64;
  ResultCode: Integer;
begin
  if PythonFound() then Exit;

  if IsArm64() then
    Url := 'https://www.python.org/ftp/python/3.12.10/python-3.12.10-arm64.exe'
  else
    Url := 'https://www.python.org/ftp/python/3.12.10/python-3.12.10-amd64.exe';
  Dest := ExpandConstant('{tmp}\python-installer.exe');

  Log('Téléchargement de Python 3.12 : ' + Url);

  try
    Size := DownloadTemporaryFile(Url, 'python-installer.exe', '', @OnDownloadProgress);
  except
    MsgBox('Téléchargement de Python impossible : ' + GetExceptionMessage + #13#10 +
           'Installez Python 3.12 depuis https://www.python.org/downloads/ ' +
           '(cochez "Add python.exe to PATH"), puis relancez Doğruluk.',
           mbError, MB_OK);
    Exit;
  end;
  Log('Installation silencieuse de Python 3.12 ...');
  Exec(Dest, '/quiet InstallAllUsers=1 PrependPath=1 Include_test=0', '',
       SW_SHOW, ewWaitUntilTerminated, ResultCode);
end;

procedure CreateVenv();
var
  R: Integer;
  AppDir, PyCmd, PipExe, PipArgs: String;
begin
  AppDir := ExpandConstant('{app}');
  PyCmd := '';
  if Exec('cmd.exe', '/c py -3 --version', '', SW_HIDE, ewWaitUntilTerminated, R) and (R = 0) then
    PyCmd := 'py -3'
  else if Exec('cmd.exe', '/c python --version', '', SW_HIDE, ewWaitUntilTerminated, R) and (R = 0) then
    PyCmd := 'python'
  else if FileExists(ExpandConstant('{commonpf}\Python312\python.exe')) then
    PyCmd := '"' + ExpandConstant('{commonpf}\Python312\python.exe') + '"';

  if PyCmd = '' then begin
    Log('Python non détecté : l''environnement sera créé au premier lancement.');
    Exit;
  end;

  Log('Création de l''environnement Python : ' + PyCmd);
  if not (Exec('cmd.exe', '/c ' + PyCmd + ' -m venv "' + AppDir + '\.venv"',
               AppDir, SW_HIDE, ewWaitUntilTerminated, R) and (R = 0)) then begin
    Log('Création du venv impossible : elle sera refaite au premier lancement.');
    Exit;
  end;

  PipExe := AppDir + '\.venv\Scripts\python.exe';
  if not FileExists(PipExe) then Exit;
  PipArgs := '-m pip install --no-cache-dir --disable-pip-version-check -q -r "' + AppDir + '\requirements.txt"';
  Log('Installation des dépendances Python ...');
  Exec('cmd.exe', '/c "' + PipExe + '" ' + PipArgs, AppDir, SW_HIDE, ewWaitUntilTerminated, R);
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Port, PortFile: String;
begin
  if CurStep = ssPostInstall then begin
    PortFile := ExpandConstant('{app}\port.txt');
    // Mise a jour silencieuse : conserver le port deja choisi.
    if not (WizardSilent() and FileExists(PortFile)) then begin
      Port := Trim(PortPage.Values[0]);
      if Port = '' then Port := '8000';
      SaveStringToFile(PortFile, Port, False);
    end;

    if WizardIsComponentSelected('deps_python') then
      EnsurePython();

    // Ne pas recreer l'environnement Python pendant une mise a jour silencieuse.
    if WizardIsComponentSelected('deps_venv') and
       not (WizardSilent() and FileExists(ExpandConstant('{app}\.venv\Scripts\python.exe'))) then
      CreateVenv();
  end;
end;
