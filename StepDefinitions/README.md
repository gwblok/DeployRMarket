# DeployR Step Definitions

See the [step definitions changelog](./CHANGELOG.md) for updates.

This folder contains DeployR step-definition exports and the files they reference.
Each step definition is a JSON export in `StepDefJSONs`. Some step definitions also depend
on referenced DeployR content items. Each content item's JSON metadata and ID-named content
folder are grouped in a friendly-name folder under `StepDefRefContent`.
`StepDefinitions.json` maps each step definition to its JSON export and referenced content.

The recommended way to import these steps is to use
`Import-StepDefinitionsFromMarket.ps1`. The script reads the market manifest, displays an
Out-GridView selection window, downloads only the selected exports and referenced content,
and imports the content items before importing the step definitions.

## Prerequisites

- PowerShell 7 or later on Windows, with `Out-GridView` available
- An elevated PowerShell session
- A local DeployR installation with `DeployRService` available
- The DeployR.Utility module at
  `C:\Program Files\2Pint Software\DeployR\Client\PSModules\DeployR.Utility`
- The DeployR client passcode available in
  `HKLM:\SOFTWARE\2Pint Software\DeployR\GeneralSettings` under `ClientPasscode`,
  or in `D:\DeployRPasscode.txt`
- Internet access to GitHub

## Import the steps

Download [Import-StepDefinitionsFromMarket.ps1](./Import-StepDefinitionsFromMarket.ps1),
open PowerShell 7 as Administrator on the DeployR server, and run it from its download folder:

```powershell
.\Import-StepDefinitionsFromMarket.ps1
```

In the selection window, use Ctrl+click to select multiple step definitions, then select
**OK**. The script downloads and imports the selected definitions and their referenced content.

By default, downloads are retained under `D:\DeployRGitHubImports` in a timestamped run
folder. To use another parent directory, pass `-DownloadPath`:

```powershell
.\Import-StepDefinitionsFromMarket.ps1 -DownloadPath 'E:\DeployRImports'
```

The script starts `DeployRService` if it is stopped, connects to the local DeployR instance,
and uses `-Force` for both content-item and step-definition imports. This creates missing
items or updates existing items that have the same IDs.

## Import a single step manually

Download the selected step-definition JSON from [StepDefJSONs](./StepDefJSONs).
Check its `referencedContentItems` in [StepDefinitions.json](./StepDefinitions.json).
For each referenced item, download both its JSON metadata and its entire ID-named content
folder, including the version folders and WIM or other content files, from its friendly-name
folder in [StepDefRefContent](./StepDefRefContent). Keep the JSON and ID-named folder
together as siblings; downloading the JSON alone is not sufficient.

Connect to DeployR in an elevated PowerShell 7 session. Import each referenced content item
before importing the step definition. For example, with the files downloaded to
`C:\Downloads`:

```powershell
Import-DeployRContentItem -SourceFile 'C:\Downloads\CustomStepDefinitionsScripts\CustomStepDefinitionsScripts-d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab.json' -Force
Import-DeployRStepDefinition -SourceFile 'C:\Downloads\Apps - Install WMI Explorer-f773b057-22c4-4a8e-bbcc-a98919189b9e.json' -Force
```

In this example, the content folder must be at
`C:\Downloads\CustomStepDefinitionsScripts\d819ff51-72a1-4e3c-bdf3-fcb69cf1bbab`.
See the [DeployR server PowerShell documentation](https://documentation.2pintsoftware.com/deployr/powershell-modules/scripting-for-deployr-server)
for connecting to DeployR.