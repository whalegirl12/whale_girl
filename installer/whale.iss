; 鲸鲸 4.0 — 安装脚本（Inno Setup 7）
;
; 设计要点：
;   1. 新安装默认装到 C:\ProgramData\WhaleGirl，安装器需要管理员权限；
;   2. 仅 data\ 授予普通用户修改权限，程序文件保持管理员保护；
;   3. runtime\wheelhouse 只是构建缓存，不进包（省 117MB）；
;   4. 安装目录仅保留运行所需文件，包括内核与离线记忆转换工具；
;   5. 运行环境全在包里：runtime\node.exe、runtime\python\（CPython 3.12 + 依赖）、
;      runtime\ffmpeg\bin\ffmpeg.exe（FFmpeg 9.1）。
;      语音适配器由包内 Python + WinRT 实现，不再安装 .NET 桌面运行时。
;      Flutter DLL 放在 EXE 同级，Flutter 资源放在 launcher_runtime\；
;      用户配置、主题和插件仍只在 data\。
;
; 正式发布由 GitHub Actions（.github/workflows/installer.yml）编译和签名。
; 版本号从命令行传入：ISCC.exe --define=AppVersion=4.0.0 installer\whale.iss
; 签名由 CI 在编译前后调用 scripts/sign-windows.ps1 完成（见 docs/打包与签名.md）。

#define AppName "鲸鲸"
#ifndef AppVersion
  #define AppVersion "4.0.0"
#endif
#define AppExe "WhaleLauncher.exe"
#define SrcDir ".."
#ifndef DocsDir
  #error 先运行 scripts/package-payload.js stage windows，再通过 --define=DocsDir 指定暂存目录中的 docs
#endif

[Setup]
AppId={{7C1E2A54-9B3D-4E88-9A21-5D6F0C4B1A77}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=鲸鲸
DefaultDirName={commonappdata}\WhaleGirl
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=admin
; 覆盖安装：升级时由 Restart Manager 检测占用，弹窗让用户关掉正在运行的鲸鲸再继续。
; RestartApplications 必须 No —— 装完 [Run] 段已经会拉起启动器，让 Inno 再拉一次会开两个。
UsePreviousAppDir=yes
DisableDirPage=no
DisableReadyPage=no
DisableWelcomePage=yes
AlwaysShowDirOnReadyPage=yes
CloseApplications=yes
RestartApplications=no
; 版本资源：CI 里 ISCC --define=AppVersion=4.0.0 打进来，安装包右键属性里能看到，
; 签名之后也能和证书信息对上。
VersionInfoVersion={#AppVersion}
VersionInfoProductVersion={#AppVersion}
VersionInfoProductName={#AppName}
VersionInfoCompany=鲸鲸
VersionInfoDescription={#AppName} 安装程序
VersionInfoCopyright=Copyright (C) 2026 鲸鲸
OutputDir=..\artifacts\setup
#ifdef Slim
OutputBaseFilename=whale-girl-{#AppVersion}-slim
#else
OutputBaseFilename=whale-girl-{#AppVersion}-setup
#endif
Compression=lzma2/ultra64
LZMADictionarySize=196608
LZMANumFastBytes=128
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\{#AppExe}
; 安装包自己的图标：编译期读，不进包（所以 launcher 源码不进包也不影响）
SetupIconFile={#SrcDir}\launcher_flutter\windows\runner\resources\app_icon.ico
SetupLogging=yes

[Languages]
Name: "chinese"; MessagesFile: "compiler:Default.isl"

[LangOptions]
LanguageName=简体中文
LanguageID=$0804
DialogFontName=Microsoft YaHei UI
WelcomeFontName=Microsoft YaHei UI

[Messages]
SetupAppTitle=安装程序
SetupWindowTitle=%1 安装向导
ButtonBack=上一步(&B)
ButtonNext=下一步(&N)
ButtonInstall=安装(&I)
ButtonCancel=取消
ButtonFinish=完成(&F)
ButtonBrowse=浏览(&B)…
ButtonWizardBrowse=浏览(&R)…
ButtonNewFolder=新建文件夹(&M)
ButtonOK=确定
ButtonYes=是(&Y)
ButtonNo=否(&N)
ConfirmTitle=确认
ExitSetupTitle=退出安装
ExitSetupMessage=安装尚未完成。现在退出将取消本次安装。%n%n确定要退出吗？
WizardSelectDir=选择安装位置
SelectDirDesc=请选择鲸鲸的安装文件夹。
SelectDirLabel3=安装目录
SelectDirBrowseLabel=点击“浏览”更换位置，或直接输入完整路径。请为鲸鲸使用单独的文件夹。
BrowseDialogTitle=选择安装文件夹
BrowseDialogLabel=请选择文件夹，然后点击“确定”。
NewFolderName=新建文件夹
DiskSpaceGBLabel=安装至少需要 [gb] GB 可用空间。
DiskSpaceMBLabel=安装至少需要 [mb] MB 可用空间。
DirExistsTitle=文件夹已存在
DirExists=文件夹已存在：%n%n%1%n%n要安装到此文件夹吗？
DirDoesntExistTitle=新建文件夹
DirDoesntExist=文件夹不存在：%n%n%1%n%n要创建此文件夹吗？
InvalidDrive=所选驱动器不存在或无法访问，请选择其他位置。
InvalidDirName=文件夹名称无效，请重新输入。
DirNameTooLong=路径过长，请选择较短的安装路径。
WizardSelectTasks=安装选项
SelectTasksDesc=选择需要的快捷方式。
SelectTasksLabel2=安装程序会在开始菜单中添加鲸鲸。你还可以选择以下选项。
WizardReady=确认安装
ReadyLabel1=即将安装 [name/ver]。
ReadyLabel2a=确认安装位置和选项后点击“安装”。如需修改，请点击“上一步”。
ReadyLabel2b=点击“安装”开始安装。
ReadyMemoDir=安装位置
ReadyMemoGroup=开始菜单
ReadyMemoTasks=安装选项
WizardPreparing=正在准备安装
PreparingDesc=正在检查安装环境。
WizardInstalling=正在安装鲸鲸
InstallingLabel=正在将程序和运行环境安装到你的电脑，请稍候。
StatusClosingApplications=正在关闭应用…
StatusCreateDirs=正在创建文件夹…
StatusExtractFiles=正在解压文件…
StatusCreateIcons=正在创建快捷方式…
StatusCreateRegistryEntries=正在保存安装信息…
StatusSavingUninstall=正在保存卸载信息…
StatusRunProgram=正在完成安装…
StatusRollback=正在撤销更改…
FinishedHeadingLabel=鲸鲸安装完成
FinishedLabel=现在可以从开始菜单启动鲸鲸。下方的可选工具可按需安装。
FinishedLabelNoIcons=鲸鲸已安装。点击“完成”退出安装向导。
ClickFinish=点击“完成”退出安装向导。
UninstallAppTitle=卸载
UninstallAppFullTitle=卸载 %1
ConfirmUninstall=确定要卸载 %1 吗？个人数据是否保留将在下一步询问。
WizardUninstalling=正在卸载
UninstallStatusLabel=正在卸载 %1，请稍候。
UninstalledAll=%1 已卸载。

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "快捷方式"; Flags: checkedonce

[Dirs]
; ProgramData 的安装目录由管理员保护；只有用户数据目录需要运行期写入。
Name: "{app}\data"; Permissions: users-modify

; 覆盖安装前先清掉「只有旧版本才有」的东西。Inno 在装文件之前统一处理这一段。
; 绝不能在这里放用户数据或运行期库：删不掉（进程占用）会让整次安装失败。
[InstallDelete]
; docs/ 是安装器管理的帮助文档，升级时先移除旧版整目录，避免旧的开发文档残留；用户数据只存 data\。
Type: filesandordirs; Name: "{app}\docs"
; Flutter 测试包曾把引擎资源写进 data\，与用户数据混放。只清这三个已确认的运行时文件，
; 不得整目录删除 data\。
Type: filesandordirs; Name: "{app}\data\flutter_assets"
Type: files; Name: "{app}\data\icudtl.dat"
Type: files; Name: "{app}\data\app.so"
; 启动器运行时由安装包完整提供，覆盖升级时清掉旧的 Flutter 资源和语音适配器。
Type: filesandordirs; Name: "{app}\launcher_runtime"
; 旧版为 WPF/语音适配器安装过 .NET 10；Flutter 依赖已移除，升级时一并清掉。
Type: filesandordirs; Name: "{app}\runtime\dotnet"
; 4.0.1 及更早：资源和人格放在 personas\ 与 resources\，4.0 起搬到 assets\。
; 整目录删 —— 这两个目录完全由安装包提供，聊天记忆与配置不在其中。
Type: filesandordirs; Name: "{app}\personas"
Type: filesandordirs; Name: "{app}\resources"
; 4.0.1 之后删掉的两个模块（webkit 控制台入口与没人调用的 B 站适配器）
Type: files; Name: "{app}\src\http\static.js"
Type: files; Name: "{app}\src\adapters\bilibili.js"
; 虚拟声卡安装包从 runtime\vb-cable 挪到安装目录根部
Type: filesandordirs; Name: "{app}\runtime\vb-cable"
#ifndef Slim
; 完整包将重新写入 cv2 兼容层。旧的二进制扩展和 winsdk 会干扰导入。
Type: filesandordirs; Name: "{app}\runtime\python\Lib\site-packages\cv2"
Type: filesandordirs; Name: "{app}\runtime\python\Lib\site-packages\opencv_python-5.0.0.93.dist-info"
Type: filesandordirs; Name: "{app}\runtime\python\Lib\site-packages\winsdk"
Type: filesandordirs; Name: "{app}\runtime\python\Lib\site-packages\winsdk-1.0.0b10.dist-info"
#endif
; FFmpeg 从 imageio-ffmpeg wheel 改为 runtime\ffmpeg\bin\ffmpeg.exe。
; 先删已知目录，ssPostInstall 再按通配清掉其他历史版本的 dist-info。
Type: filesandordirs; Name: "{app}\runtime\python\Lib\site-packages\imageio_ffmpeg"
Type: filesandordirs; Name: "{app}\runtime\python\Lib\site-packages\imageio_ffmpeg-0.8.1.dist-info"
; 旧测试版把 Key 放在独立的第 3 步，新版在第 2 步显示 Key。
Type: files; Name: "{app}\手机远程控制\3 - 显示配对 Key.cmd"

; 注意：这里绝不能写 *.zip。CPython embeddable 的标准库就是
; runtime\python\python312.zip，排掉它用户装完 python 直接报
; "No module named encodings"（4.0 的 CI 烟测就是这么抓到的）。
[Files]
; 这里必须逐项列目录，不能用 "..\*" + 一大堆 Excludes：
; Inno 的通配符会跨路径分隔符匹配，按目录名写的通配符会把 site-packages 里
; comtypes\tools、pywin\tools 这类**任意层级**的 tools 目录整片吃掉
; （4.0 的 CI 烟测就是这么发现 comtypes.tools 缺文件的）。
Source: "..\launcher_flutter\build\windows\x64\runner\Release\WhaleLauncher.exe"; DestDir: "{app}"; Flags: ignoreversion
; Flutter 引擎和插件 DLL 必须和 EXE 同级，否则 Windows 在进入 wWinMain 前就找不到入口依赖。
Source: "..\launcher_flutter\build\windows\x64\runner\Release\*.dll"; DestDir: "{app}"; Flags: ignoreversion; Attribs: hidden
; Flutter 资源、AOT 库、ICU 数据和语音适配器属于程序运行时，不进入用户 data\。
Source: "..\launcher_flutter\build\windows\x64\runner\Release\launcher_runtime\*"; DestDir: "{app}\launcher_runtime"; \
    Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\launcher_flutter\scripts\local-stickers.cjs"; DestDir: "{app}\launcher_flutter\scripts"; Flags: ignoreversion
Source: "..\launcher_flutter\scripts\diagnostic-report.cjs"; DestDir: "{app}\launcher_flutter\scripts"; Flags: ignoreversion
Source: "..\server.js"; DestDir: "{app}"; Flags: ignoreversion; Attribs: hidden
; 诊断页入口会继续调用 uia-diag.py，两个脚本必须一起安装。
Source: "..\scripts\tools\uia-check.py"; DestDir: "{app}\scripts\tools"; Flags: ignoreversion
Source: "..\scripts\tools\uia-diag.py"; DestDir: "{app}\scripts\tools"; Flags: ignoreversion
Source: "..\scripts\vb-cable-pack45.json"; DestDir: "{app}\scripts"; Flags: ignoreversion
Source: "..\scripts\migrate-memory.js"; DestDir: "{app}\scripts"; Flags: ignoreversion
Source: "..\scripts\migrate\import-4.0.js"; DestDir: "{app}\scripts\migrate"; Flags: ignoreversion
Source: "..\scripts\migrate\archive.js"; DestDir: "{app}\scripts\migrate"; Flags: ignoreversion
Source: "..\scripts\migrate\upgrade-maintenance.js"; DestDir: "{app}\scripts\migrate"; Flags: ignoreversion
Source: "..\package.json"; DestDir: "{app}"; Flags: ignoreversion; Attribs: hidden
Source: "..\config\config.example.json"; DestDir: "{app}\config"; Flags: ignoreversion
; 只收录独立暂存目录中的文档白名单，不递归复制仓库 docs。
Source: "{#DocsDir}\*"; DestDir: "{app}\docs"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\src\*"; DestDir: "{app}\src"; Flags: ignoreversion recursesubdirs createallsubdirs; Excludes: "__pycache__\*,*.pyc"
Source: "..\bridge\*"; DestDir: "{app}\bridge"; Flags: ignoreversion recursesubdirs createallsubdirs; Excludes: "__pycache__\*,*.pyc,*.md"
Source: "..\assets\personas\*"; DestDir: "{app}\assets\personas"; Flags: ignoreversion recursesubdirs createallsubdirs; Excludes: "persona-fight.json,persona-tieba.json"
      Source: "..\assets\*.txt"; DestDir: "{app}\assets"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\assets\stickers\*"; DestDir: "{app}\assets\stickers"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\tools\remote-console\1 - 下载或安装 Tailscale.cmd"; DestDir: "{app}\手机远程控制"; Flags: ignoreversion
Source: "..\tools\remote-console\2 - 一键打开控制台.cmd"; DestDir: "{app}\手机远程控制"; Flags: ignoreversion
Source: "..\tools\remote-console\3 - 一键复制手机访问地址.cmd"; DestDir: "{app}\手机远程控制"; Flags: ignoreversion
Source: "..\tools\remote-console\windows-setup.ps1"; DestDir: "{app}\手机远程控制"; Flags: ignoreversion
Source: "..\tools\remote-console\server.js"; DestDir: "{app}\手机远程控制"; Flags: ignoreversion
Source: "..\tools\remote-console\launcher-control.js"; DestDir: "{app}\手机远程控制"; Flags: ignoreversion
Source: "..\tools\remote-console\desktop-proxy.js"; DestDir: "{app}\手机远程控制"; Flags: ignoreversion
Source: "..\tools\remote-console\linux-adapter.js"; DestDir: "{app}\手机远程控制"; Flags: ignoreversion
Source: "..\tools\remote-console\README.md"; DestDir: "{app}\手机远程控制"; Flags: ignoreversion
Source: "..\tools\remote-console\public\*"; DestDir: "{app}\手机远程控制\public"; Flags: ignoreversion recursesubdirs createallsubdirs
; runtime：内置 node.exe + CPython；wheelhouse 是构建缓存，旧的 dotnet/ 不进包
; （它也是 CPython 标准库 python312.zip 所在目录，所以绝不能整体排除 *.zip）
; 注意：pythonwin 目录里放着 win32ui.pyd / win32uiole.pyd，wechatauto 截图要用，绝不能整目录排除。
; 静态图像匹配由 bridge/compat/cv2 的轻量实现完成，运行时不再携带 OpenCV。
#ifndef Slim
Source: "..\runtime\*"; DestDir: "{app}\runtime"; Flags: ignoreversion recursesubdirs createallsubdirs; \
    Excludes: "python\Lib\site-packages\PyWin32.chm,*.pdb,*.pyc,wheelhouse\*,.temp\*,.uv-cache\*,.built,__pycache__\*,vb-cable\*,dotnet\*"
#endif
; 虚拟声卡安装包放在安装目录根部：用户反馈在 runtime 深处根本找不到。
; 官方 Pack45 内文件必须同目录，所以整文件夹搬，不拆散。
Source: "..\runtime\vb-cable\*"; DestDir: "{app}\VB-CABLE虚拟声卡"; \
    Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon
Name: "{group}\手机远程控制"; Filename: "{app}\手机远程控制"

[Run]
Filename: "{app}\{#AppExe}"; Description: "启动{#AppName}"; Flags: postinstall nowait skipifsilent runasoriginaluser
Filename: "{app}\VB-CABLE虚拟声卡\VBCABLE_Setup_x64.exe"; Description: "安装 VB-CABLE 虚拟声卡（语音发送，可选）"; Verb: "runas"; Flags: shellexec postinstall skipifsilent unchecked; Check: FileExists(ExpandConstant('{app}\VB-CABLE虚拟声卡\VBCABLE_Setup_x64.exe'))
Filename: "{cmd}"; Parameters: "/c ""{app}\手机远程控制\1 - 下载或安装 Tailscale.cmd"""; Description: "配置 Tailscale（手机远程控制，可选）"; Flags: postinstall nowait skipifsilent unchecked runasoriginaluser; Check: FileExists(ExpandConstant('{app}\手机远程控制\1 - 下载或安装 Tailscale.cmd'))

[UninstallDelete]
; 安装标记只在安装目录存在；卸载时清掉，避免残留目录被误认成安装态。
Type: files; Name: "{app}\.whale-installed.json"
; 安装时排除了 __pycache__，运行时又会生成其他文件；卸载器不认安装清单外的东西，
; 所以应用自有代码、资源和 runtime 目录必须在卸载时递归清理。
Type: filesandordirs; Name: "{app}\runtime"
Type: filesandordirs; Name: "{app}\bridge"
Type: filesandordirs; Name: "{app}\examples"
Type: filesandordirs; Name: "{app}\src"
Type: filesandordirs; Name: "{app}\assets"
Type: filesandordirs; Name: "{app}\launcher_runtime"
Type: filesandordirs; Name: "{app}\docs"
; 安装目录内的 data 属于用户数据：卸载时保留，只清运行时垃圾
Type: filesandordirs; Name: "{app}\data\media-cache"
; 用户备份默认保留，重装时仍可恢复。

[Code]

{ ── 升级 / 卸载前关掉正在运行的鲸鲸 ──────────────────────────────
  Setup 段的 CloseApplications=yes 走的是 Restart Manager。旧版启动器默认提权，
  手动以管理员启动也会提权，RM 停不掉完整性级别更高的进程，于是覆盖
  WhaleLauncher.exe 时停在「DeleteFile failed; code 5 拒绝访问」的重试框里，用户
  只能自己关掉鲸鲸再点 Try again。

  这里改成自己动手，顺序是「先检测、后提权」：没在运行就一个 UAC 都不弹；
  真在运行才用 runas 跑 taskkill /T，连同它拉起来的内核 node.exe 与桥接
  python.exe 一起结束——那两个子进程还占着 runtime\ 里的文件。 }

const
  AppExeName = 'WhaleLauncher.exe';

var
  InstallMode: TInputOptionWizardPage;
  PreviousDir: String;

function IsWhaleDir(const Dir: String): Boolean;
begin
  Result := FileExists(AddBackslash(Dir) + AppExeName) and
    (FileExists(AddBackslash(Dir) + '.whale-installed.json') or
     FileExists(AddBackslash(Dir) + 'server.js'));
end;

procedure InitializeWizard();
var
  DirField: TNewEdit;
begin
  { 由 Inno 解析上次安装位置和 /DIR，静默部署不额外改写调用方的目录。 }
  if WizardSilent or not IsWhaleDir(WizardDirValue) then Exit;
  PreviousDir := WizardDirValue;
  InstallMode := CreateInputOptionPage(wpWelcome, '选择安装方式',
    '检测到已安装的鲸鲸。请选择本次安装的位置。',
    '当前安装位置' + #13#10 + ' ' + #13#10 + ' ', True, False);
  DirField := TNewEdit.Create(InstallMode);
  DirField.Parent := InstallMode.Surface;
  DirField.SetBounds(0, ScaleY(18), InstallMode.SurfaceWidth, WizardForm.DirEdit.Height);
  DirField.ReadOnly := True;
  DirField.Text := PreviousDir;
  DirField.Hint := PreviousDir;
  DirField.ShowHint := True;
  InstallMode.Add('覆盖更新（推荐），保留配置、记忆和插件');
  InstallMode.Add('安装到其他位置，旧程序和数据留在原目录，不自动迁移');
  InstallMode.SelectedValueIndex := 0;
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := False;
  if (PageID = wpSelectDir) and (PreviousDir <> '') then
    Result := InstallMode.SelectedValueIndex = 0;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
begin
  Result := True;
  if PreviousDir = '' then Exit;
  if CurPageID = InstallMode.ID then
  begin
    if InstallMode.SelectedValueIndex = 0 then
      WizardForm.DirEdit.Text := PreviousDir;
  end
  else if CurPageID = wpSelectDir then
  begin
    if CompareText(RemoveBackslashUnlessRoot(ExpandFileName(WizardDirValue)),
                   RemoveBackslashUnlessRoot(ExpandFileName(PreviousDir))) = 0 then
    begin
      MsgBox('请选择其他文件夹。如需在原位置更新，请返回上一步选择“覆盖更新”。', mbInformation, MB_OK);
      Result := False;
    end;
  end;
end;

{ tasklist 按镜像名探测：不需要提权就能看到同一用户下提权运行的进程，
  比 Get-Process 的 Path 属性稳（后者对更高完整性级别的进程直接拒绝访问）。 }
function IsAppRunning(): Boolean;
var
  TmpFile, Cmd: String;
  Lines: TArrayOfString;
  I, ExitCode: Integer;
begin
  Result := False;
  TmpFile := ExpandConstant('{tmp}\app-running.txt');
  DeleteFile(TmpFile);
  Cmd := '/c tasklist /FI "IMAGENAME eq ' + AppExeName + '" /NH > "' + TmpFile + '"';
  if not Exec(ExpandConstant('{cmd}'), Cmd, '', SW_HIDE, ewWaitUntilTerminated, ExitCode) then
  begin
    Log('IsAppRunning：tasklist 启动失败，按「没在运行」处理（会退回 Inno 自己的占用提示）');
    Exit;
  end;
  if not LoadStringsFromFile(TmpFile, Lines) then
  begin
    Log('IsAppRunning：tasklist 没有输出，按「没在运行」处理');
    Exit;
  end;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    { 没匹配到时 tasklist 输出的是一句提示（英文/中文视系统语言而定），
      只有真进程行里才有 ".exe"，用它区分，免得误判成「在运行」。 }
    if (Pos('.exe', Lines[I]) > 0) and (Pos('INFO:', Lines[I]) = 0) then
    begin
      Result := True;
      Break;
    end;
  end;
  if not Result then Log('IsAppRunning：没检测到 ' + AppExeName);
end;

function KillAppProcesses(): Boolean;
var
  Params: String;
  ExitCode: Integer;
begin
  Params := '/c taskkill /F /T /IM ' + AppExeName + ' >nul 2>nul';

  { 先按当前权限试一次：启动器若本来就是普通权限跑的，这一步就够，省掉一次 UAC }
  Exec(ExpandConstant('{cmd}'), Params, '', SW_HIDE, ewWaitUntilTerminated, ExitCode);
  { taskkill 返回时进程可能还没完全退出，稍等再探，免得误判成「没杀掉」}
  Sleep(600);
  Result := not IsAppRunning();
  if Result then Exit;

  { 提权再来一次。UAC 被取消时 ShellExec 返回 False，按「没杀掉」处理 }
  Log('当前权限结束不了鲸鲸（多半是提权运行），改用 runas');
  if not ShellExec('runas', ExpandConstant('{cmd}'), Params, '', SW_HIDE,
                   ewWaitUntilTerminated, ExitCode) then
    Exit;
  Sleep(600);
  Result := not IsAppRunning();
end;

{ Inno 的钩子：返回非空字符串 = 中止安装并把它当错误显示。
   放在这里而不是 CurStepChanged(ssInstall)，是因为它在 InstallDelete / Files 段
   之前跑，exe 还没被换掉，这时关掉才有意义。 }
#ifdef Slim
function RuntimeMatches(): Boolean;
var
  Dir: String;
begin
  Dir := ExpandConstant('{app}\runtime\');
  Result := False;
  try
    Result := FileExists(Dir + 'python\Lib\site-packages\wechatauto\__init__.py') and
      FileExists(Dir + 'manifest.json') and
      FileExists(Dir + 'ffmpeg\bin\ffmpeg.exe') and
      (CompareText(GetSHA256OfFile(Dir + 'runtime-id.txt'), '{#GetSHA256OfFile("..\runtime\runtime-id.txt")}') = 0) and
      (CompareText(GetSHA256OfFile(Dir + 'node.exe'), '{#GetSHA256OfFile("..\runtime\node.exe")}') = 0) and
      (CompareText(GetSHA256OfFile(Dir + 'python\python.exe'), '{#GetSHA256OfFile("..\runtime\python\python.exe")}') = 0) and
      (CompareText(GetSHA256OfFile(Dir + 'python\python312.zip'), '{#GetSHA256OfFile("..\runtime\python\python312.zip")}') = 0) and
      (CompareText(GetSHA256OfFile(Dir + 'ffmpeg\bin\ffmpeg.exe'), '{#GetSHA256OfFile("..\runtime\ffmpeg\bin\ffmpeg.exe")}') = 0);
  except
    Result := False;
  end;
end;
#endif

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
#ifdef Slim
  if not RuntimeMatches() then
  begin
    Result := '精简包需要匹配的已安装运行库。请选择原安装目录或下载完整安装包。';
    Exit;
  end;
#endif
  Result := '';
  if not IsAppRunning() then
  begin
    { 绝大多数情况走这里：没开着，零打扰地继续 }
    Log('PrepareToInstall：鲸鲸没在运行，直接安装');
    Exit;
  end;

  Log('PrepareToInstall：检测到鲸鲸正在运行');
  if not WizardSilent then
    if SuppressibleMsgBox('检测到鲸鲸正在运行（旧版本）。' + #13#10#13#10 +
           '安装会先把它关掉——正在生成的回复会中断，聊天记忆和 Key 不受影响。' + #13#10 +
           '继续吗？', mbConfirmation, MB_OKCANCEL, IDOK) <> IDOK then
    begin
      Result := '已取消：请先关闭鲸鲸，再运行安装包。';
      Exit;
    end;

  if KillAppProcesses() then
    Log('已关闭正在运行的鲸鲸')
  else
    Result := '没能关闭正在运行的鲸鲸（' + AppExeName + '）。' + #13#10#13#10 +
              '请手动退出鲸鲸（任务管理器结束 WhaleLauncher.exe）后重试。';
end;

procedure RemoveLegacyImageioFFmpeg();
var
  SitePackages: String;
  FindRec: TFindRec;
begin
  SitePackages := ExpandConstant('{app}\runtime\python\Lib\site-packages\');
  DelTree(SitePackages + 'imageio_ffmpeg', True, True, True);
  if FindFirst(SitePackages + 'imageio_ffmpeg-*.dist-info', FindRec) then
  begin
    repeat
      DelTree(SitePackages + FindRec.Name, True, True, True);
    until not FindNext(FindRec);
    FindClose(FindRec);
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  Log('CurStepChanged 触发，CurStep=' + IntToStr(Ord(CurStep)));
  if CurStep = ssPostInstall then
  begin
    { 空目录残留：Inno 会按源树把 runtime\wheelhouse 建出来（里面的文件已经被
      Files 段的 Excludes 排除，117MB 不会进包）。装完顺手删掉这个空目录，
      别在用户机器上留个看不懂的 wheelhouse。 }
    DelTree(ExpandConstant('{app}\runtime\wheelhouse'), True, True, True);

    { [InstallDelete] 已经把 runtime\vb-cable 里的旧文件清掉了，但 [Files] 的 runtime 那条
      带 createallsubdirs，装文件时又会把 vb-cable 这个空目录建回来。这里补一刀，
      不然升级完目录里会留一个空的 runtime\vb-cable，用户看着像个坏掉的旧版本。 }
    DelTree(ExpandConstant('{app}\runtime\vb-cable'), True, True, True);

    { runtime 条目带 createallsubdirs，会把已排除的旧 dotnet\ 再建出来；
      新版不再需要它，装完明确删掉。 }
    DelTree(ExpandConstant('{app}\runtime\dotnet'), True, True, True);

    { 安装标记：启动器只读它来区分“安装目录”和源码 checkout，不据此判断版本。 }
    RemoveLegacyImageioFFmpeg();
    if not SaveStringToFile(ExpandConstant('{app}\.whale-installed.json'),
      '{"schemaVersion":1,"installer":"whale-girl"}', False) then
      Log('写入 .whale-installed.json 失败');

  end;
end;

{ 卸载：问一句要不要连个人数据一起删。默认「不删」（MB_DEFBUTTON2），
  静默卸载（/VERYSILENT /SUPPRESSMSGBOXES）走默认 = 保留数据，而且不会卡住。

  必须用 SuppressibleMsgBox：MsgBox 不认 /SUPPRESSMSGBOXES，静默卸载会一直
  停在这个对话框上（CI 烟测就是这么发现它卡了 180 秒的），用户用第三方卸载工具
  （都是静默调用）也会永远卡住。 }
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    { 卸载同样会被占用的 exe 卡住（卸载器也一样删不掉运行中的文件），
      静默卸载不提问直接关——第三方卸载工具都是静默调用，弹框会卡住它们。 }
    if IsAppRunning() then
    begin
      if WizardSilent or
         (SuppressibleMsgBox('鲸鲸正在运行，需要先关闭才能卸载。现在关闭并继续？',
              mbConfirmation, MB_OKCANCEL, IDOK) = IDOK) then
        KillAppProcesses();
    end;

    if SuppressibleMsgBox('是否同时删除个人数据？' + #13#10#13#10 +
              'data\ 里存着 API Key、聊天记忆、人设和提醒；删掉之后无法恢复。' + #13#10 + #13#10 +
              '选「是」= 个人数据也一起删，应用程序全部移除；选「否」= 保留个人数据，重装后还能接着用。',
              mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES then
    begin
      Log('用户选择：连个人数据一起删除');
      DelTree(ExpandConstant('{app}\data'), True, True, True);
      DelTree(ExpandConstant('{app}\wechatauto_db'), True, True, True);
      DelTree(ExpandConstant('{app}\wechatauto_logs'), True, True, True);
      DelTree(ExpandConstant('{app}\backup'), True, True, True);
      DeleteFile(ExpandConstant('{app}\config.json'));
    end
    else
      Log('用户选择：保留个人数据');
  end;
end;
