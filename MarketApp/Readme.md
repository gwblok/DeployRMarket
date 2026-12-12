# DeployR Market App

Browse DeployRMarket and import step definitions and their referenced content into
a local or remote DeployR server from Windows. Two editions share the same
PowerShell 7 worker and settings: a native WinUI 3 application and the original
PowerShell/WPF application. Both run without an app installer.

## WinUI 3 edition

The native edition has Fluent navigation, light/dark/system themes, a searchable
multi-select catalog, a selected-step details pane, native conflict dialogs, and
a collapsible activity drawer. Navigation adapts to the window width.
Applications, Scripts, and Task Sequences remain explicitly marked as coming soon.

The **Your DeployR server** navigation section becomes available after connecting.
It provides searchable lists of custom step definitions (excluding
read-only built-in definitions), content items, and Windows x64 boot images.
Selecting a content item loads its full metadata, including content-item tags
and tags for each version. Untagged items and versions display **None**.
Select a boot image to see its status, relative path, and certificate, drivers,
StifleR client, Windows recovery environment, and extra-files content references,
including assigned versions. Unassigned references show **Not set**; unresolved
content IDs are identified explicitly. Click an assigned boot-image content
reference to open and select that content item, including its item and version tags.
Each page loads live data when opened;
use **Refresh server** to reload changes made elsewhere. Disconnecting or changing
connection settings clears these views and disables their navigation entries.
Boot-image assignments remain read-only; these pages never regenerate images.

### Activate versions and bulk-edit content metadata

Content metadata updates require permission to edit the corresponding content
items/versions on the connected DeployR server. No content files are uploaded.

1. In **Content items**, select an item and choose **Activate version** beside
   the desired version. Review the confirmation before applying the status change.
2. For multiple changes, open **Bulk edit content**. This loads full metadata
   for each content item and can take longer on large servers.
3. Explicitly select **item tags** rows for content-item tags and **vN** rows
   for version tags/status. No versions are selected automatically. Changing
   the search filter or refreshing clears the selection.
4. Choose a version status (**Active**, **In development**, **Deprecated**, or
   no change) and/or a tag operation (**Add**, **Remove**, **Replace all**,
   **Clear all**, or no change). Enter tags separated by commas. Status changes
   apply only to selected version rows; tags apply to each selected row.
5. Choose **Review and apply**, review the server, exact targets, and changes,
   then confirm. Cancelling makes no server changes.

All selected targets are read and their affected fields checked before the first
write. If those fields changed since loading, refresh and review again. Unrelated
metadata and unselected versions are preserved. Writes are not transactional:
successful updates remain if another target fails, or the operation is cancelled.
Each write is read back to verify its affected fields. The notification and activity
log report updated, unchanged, and failed targets, including permission errors.
If a connection is interrupted, refresh to verify the server's actual state.

1. Run `Start-MarketApp-WinUI.cmd` from this checkout after building, or launch
   `WinUI\artifacts\win-x64\DeployRMarket.exe` directly.
2. Existing settings and optionally saved passcodes load from
   `%ProgramData%\DeployRMarket`. The native edition uses the same Windows DPAPI
   format as the PowerShell edition. It starts disconnected.
3. Use **Settings** to configure your server and client. **Check client** reads
   the module manifest and the client engine DLL's file version without importing
   or executing the client. **Download client** requires starting the EXE as
   administrator.
4. Connect, select **Step definitions**, and refresh the catalog if necessary.
   Select rows with the checkboxes, then choose **Import selected**. Conflict
   decisions and import safeguards are enforced by the same worker as before.
5. Expand **Activity & operation log** for progress and diagnostic details.
   Errors are also displayed in the page's notification bar.

The x64 publish folder is self-contained for .NET and the Windows App SDK, but
**PowerShell 7 must still be installed and available as `pwsh.exe`**. Copy or ZIP
the **entire** publish folder, including its `Worker` subfolder and
`DeployRMarket.pri`; copying just the EXE will not work. The initial release is
approximately 215 MB uncompressed because it includes its runtimes. Windows 11
is recommended; validation was performed on Windows 11 x64.
Dependency licenses and notices are included under `ThirdPartyNotices`; retain
them when redistributing the release.

The original `Start-MarketApp.cmd` still launches the WPF edition. Avoid editing
settings in both editions simultaneously: they share one settings file.

### Build the native edition

Requires Windows x64, a .NET 10 SDK, and NuGet access. The project restores
Windows build tools from NuGet; a full Visual Studio installation is not needed.
From the `MarketApp` directory:

```powershell
.\Build-WinUI.ps1
```

The build script prefers the SDK at
`%LOCALAPPDATA%\DeployRMarket\BuildTools\dotnet\dotnet.exe`, if present, then
`dotnet.exe` on PATH. An explicit SDK can be selected with `-DotNetPath`.
The default publish output remains `WinUI\artifacts\win-x64`. Each successful
build also creates `WinUI\releases\1.0.YYMM.DDHH\DeployRMarket-1.0.YYMM.DDHH-win-x64.zip`
and sets the application version to `1.0.YYMM.DDHH` using local build time
(for example, `1.0.2612.1210` for December 12, 2026 at 10 AM). Both output
directories are excluded from Git. The version has hourly precision: an existing
release is never overwritten, so wait until the next hour to build again.
An `-OutputDirectory` override must not overlap `WinUI\releases`.
Source Link is disabled because its current GitHub provider rejects this
repository's SHA-256 Git object IDs. This does not affect application behavior.

For packaging details, see Microsoft's
[self-contained Windows App SDK deployment guide](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/self-contained-deploy/deploy-self-contained-apps).

## Prerequisites

- Windows x64, PowerShell 7, and access to GitHub.
- A DeployR server reachable over HTTPS with a certificate trusted by Windows.
- Permission to import content items and step definitions on that server.
- The DeployR.Utility module from an installed DeployR client, or permission to
  run the app as administrator to download and extract the client from the server.

Client download uses the x64 client WIM exposed by the DeployR bootstrap content
endpoint. It can be hundreds of megabytes. The app extracts it without running the
bootstrap or starting a task sequence. HTTPS certificate validation is required;
the app does not independently verify the client package signature.

## Get started with the PowerShell/WPF edition

1. Copy the entire `MarketApp` folder to the Windows computer and run
   `Start-MarketApp.cmd`. If downloading the client, run the launcher as
   administrator. The app does not install PowerShell.
2. Open **Settings** and enter the server URL, for example
   `https://deployr.example.com:7281`. Choose the download folder and theme.
3. If the client is installed, check its DeployR.Utility module path. Otherwise,
   select **Download client** to download and extract it under
   `C:\ProgramData\DeployRMarket\Clients\<ClientVersion>`. The folder name is read
   from the downloaded client assembly, not generated randomly. An existing
   folder with matching client and module versions is reused. The module path
   is updated on success.
4. Enter a passcode if required. To remember it on this computer, select
   **Save passcode to settings file** beside **Passcode**. This option is off by
   default; when enabled, the settings file contains only a Windows-encrypted
   value, not plaintext. Settings are saved when you close the app, select
   **Save settings**, or start a connection/import. Passcodes are never included
   in operation request files or logs.
   When left blank, DeployR.Utility uses its normal authentication flow; any
   console output from that flow is shown in **Activity**.
5. Select **Connect** above the tabs to authenticate and verify read access to
   the server's step-definition metadata. The indicator turns amber while
   connecting, green on success, or red on failure. Review **Activity** for errors.
6. On **Step Definitions**, select **Refresh catalog**, search if desired, and
   select one or more rows using Ctrl or Shift. Select **Import selected**, review
   the initial confirmation, and review any conflicts found by the server scan.

The app downloads the selected JSON exports and each unique referenced content
item and scans both content items and step definitions before any server writes.
Approved content items are imported first, followed by their step definitions.
If referenced content already has matching configuration, versions, sizes, and
hashes on the server, it is reused without a write. Local names, descriptions,
and tags are preserved; timestamps and counts are ignored in this comparison.
Changed or missing dependencies still require
content-item import permission; forbidden writes are not skipped.
Downloads remain in a new run folder under the configured download folder.
Review **Activity** for the result; imports that fail partway through may already
have changed server items.

## Import conflicts and overwrites

- **No matching GUID or name:** create a new item.
- **Matching GUID:** ask whether to overwrite that item. **Yes** updates the
  matching GUID directly; **No** skips it. The prompt shows both the incoming
  name and the server's existing name.
- **Same name, different GUID:** always ask separately, even when automatic
  overwriting is enabled. **Yes** continues using the incoming GUID and may
  produce duplicate names. Existing name-only matches are never overwritten
  or remapped. **No** skips the incoming item.
- **Unchanged referenced content:** reuse it without a write or overwrite prompt.
- **Cancel** on either conflict prompt cancels the entire import before any
  server changes. Skipping required content also skips its dependent step
  definitions. Content needed only by skipped steps is not imported.

**Always overwrite existing items** in Settings is off by default and is saved
between launches. It approves only GUID-based overwrites, not name-only
collisions. Activity distinguishes **Creating**, **Updating**, **Reusing**, and
**Skipping**, with totals at completion. Existing GUIDs use direct update calls
instead of deliberately failing a create request first.

The worker checks matches again after the dialogs close. If GUID/name matches
or content-reuse eligibility changed, no writes are made and you must scan
again. The server does not provide an atomic scan-and-import transaction;
changes made during the subsequent writes can still cause failure. New-item
creation never falls back to overwriting an item that appeared in the meantime.

## Connection and client status

The header shows whether DeployR.Utility is available in ProgramData or at an
external path, along with the module manifest version and client assembly
version. The path is available in the status tooltip. Missing or unreadable
modules are reported explicitly; unavailable version information is shown as
unknown rather than guessed. Downloaded clients have a `market-client.json` tag
in their version folder containing the source server, download time, module
path, module version, and client version. Versions are read again from the local
files on launch, including clients downloaded by earlier app versions.

The app keeps an authenticated background PowerShell session alive until it
closes. After a successful connection, subsequent imports and Connect checks
reuse that session without calling the sign-in flow again. The connection is
verified with a read-only server operation before importing; if access has
expired or been revoked, the app reports the error and asks you to select
**Connect** rather than silently starting another browser sign-in.

The indicator records the **last successful check**, with its time; it is not a
continuous server-health monitor. Changing the server URL, module path, or
passcode invalidates the session. A new launch starts disconnected.
Passcodes stay in memory while the app is open. If saving is enabled, the saved
passcode is decrypted into the password field on the next launch; this does not
save an authenticated session or automatically connect to the server.
To change the signed-in account, select **Disconnect**, then **Connect** and
choose the intended account. Disconnect discards this app's in-memory session;
it does not sign you out of your browser.

If you close the sign-in browser or an operation takes too long, select
**Cancel operation**. You can also close the app and confirm cancellation.
Cancellation stops this app's worker and discards its authentication; it does
not close your browser or other PowerShell sessions. Already-imported server
items are not rolled back. Select Connect to sign in again after cancelling.

## Storage and settings

By default, settings, the cached catalog, operation requests and logs, downloaded
clients, and downloaded market content are under `C:\ProgramData\DeployRMarket`.
The content download folder can be changed in **Settings**. Light, dark, and
Windows system theme options are available.

The optional saved passcode is stored in `settings.json` using Windows DPAPI
protection for the current Windows user on the current computer. Copying the
app or settings to a different user/computer does not transfer a usable passcode;
re-enter it there. If decryption fails, the app displays a warning and leaves
the password field empty. Uncheck **Save passcode to settings file** and save
settings (or close normally) to remove the encrypted value; the current
in-memory passcode and connection remain available until changed/disconnected.
Encryption protects the saved file, not against processes running as your
Windows user or an administrator. Keep the option disabled on shared accounts.

If settings cannot be saved on exit, the app offers to keep the window open so
you can correct the problem, or close without saving.
Restrict write access to this directory and the application folder to trusted
administrators and users: the app loads executable code from the client directory.

## Tests

Run the isolated worker and settings tests from the `MarketApp` folder:

```powershell
pwsh -NoProfile -File .\Tests\MarketWorker.Tests.ps1
pwsh -NoProfile -File .\Tests\Settings.Tests.ps1
pwsh -NoProfile -File .\Tests\WinUI.Settings.Tests.ps1
```

For the native settings and worker-bridge tests, use a .NET 10 SDK:

```powershell
dotnet run --project .\Tests\WinUITests\WinUITests.csproj
```

If using the user-local SDK rather than PATH:

```powershell
& "$env:LOCALAPPDATA\DeployRMarket\BuildTools\dotnet\dotnet.exe" run --project .\Tests\WinUITests\WinUITests.csproj
```

The worker tests use mock GitHub responses and a mock DeployR module; they do not
import anything into a server. Mocked client setup tests require administrator
rights and are skipped otherwise. The settings test opens app windows on an
interactive Windows desktop and uses an isolated temporary data directory. It
also verifies connection status, module/client versions, conflict dialogs,
overwrite preference persistence, and encrypted passcode save/restore/removal
with a mock module.
The native UI test requires a published EXE and an interactive desktop. It also
uses an isolated ProgramData directory and mock server; it does not change a real
DeployR server. The native bridge tests verify DPAPI compatibility with PowerShell
in both directions, actual worker process reuse, cancellation, and recovery.

## Troubleshooting and limitations

- If client extraction fails, start the app as administrator and confirm enough
  disk space is available. The operation log is under `Runs` in the data folder.
- If connection or download fails, verify the server URL, certificate trust,
  permissions, and GitHub access. The public GitHub API may rate-limit requests.
- If an import returns **403 Forbidden** after a successful connection check,
  the server refused a write even though reading metadata worked. Check the
  signed-in account's DeployR permissions to create/update content items and
  step definitions. If needed, use Disconnect and Connect to select another
  authorized account. Windows elevation does not grant DeployR server access.
  The app retains the session and downloads and does not retry the forbidden
  write or automatically change accounts.
- If the app cannot start scripts, check your PowerShell execution policy and
  whether downloaded files are blocked by Windows.
- If the native app reports a XAML startup error, rebuild with `Build-WinUI.ps1`
  and copy the complete release folder. The build verifies the application's
  compiled XAML resource index is present; do not omit `DeployRMarket.pri`.
- The native EXE is an unsigned development build. Organizations requiring
  signed applications need a code-signing step before distributing it.
- Only the Step Definitions catalog is implemented. Applications, Scripts, and
  Task Sequences are placeholders.
- Automatic client download currently supports x64 only and assumes the client
  WIM location used by the current DeployR bootstrap. Existing installed modules
  can be selected in Settings. PowerShell 7 must be installed separately.
- The app does not automatically update an extracted client when the server is
  upgraded. Download a new client after an upgrade when appropriate.
