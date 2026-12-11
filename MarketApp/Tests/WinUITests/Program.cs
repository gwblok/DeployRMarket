using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using DeployRMarket;

var root = Path.Combine(Path.GetTempPath(), $"DeployRMarketNativeTests-{Guid.NewGuid():N}");
Directory.CreateDirectory(root);
var oldLog = Environment.GetEnvironmentVariable("MARKET_NATIVE_TEST_LOG");
var log = Path.Combine(root, "connect.log");
Environment.SetEnvironmentVariable("MARKET_NATIVE_TEST_LOG", log);
try
{
    var store = new SettingsStore(Path.Combine(root, "data"));
    var passcode = "fixture-native-passcode";
    var defaults = store.Load();
    Check(!defaults.SavePasscode && !defaults.AlwaysOverwrite, "Sensitive and destructive preferences must default off.");
    defaults.Server = "https://example.test:7281";
    defaults.ModulePath = Path.Combine(root, "PSModules", "DeployR.Utility", "DeployR.Utility.psd1");
    store.Save(defaults, passcode);
    Check(!File.ReadAllText(store.SettingsPath).Contains(passcode) && store.Load().ProtectedPasscode == "", "A non-opted-in passcode was persisted.");
    defaults.SavePasscode = true;
    defaults.AlwaysOverwrite = true;
    store.Save(defaults, passcode);
    Check(store.RestorePasscode(store.Load()) == passcode && store.Load().AlwaysOverwrite, "Native settings round trip failed.");
    Check(!File.ReadAllText(store.SettingsPath).Contains(passcode), "A saved passcode must not be plaintext.");

    var legacyDecoded = await PowerShellAsync(
        "$s = Get-Content -LiteralPath $env:MARKET_TEST_SETTINGS -Raw | ConvertFrom-Json; " +
        "$secure = ConvertTo-SecureString $s.protectedPasscode; [Net.NetworkCredential]::new('', $secure).Password",
        store.SettingsPath);
    Check(legacyDecoded.Trim() == passcode, "PowerShell could not decrypt the native saved passcode.");
    var legacyCipher = await PowerShellAsync(
        "$value = [Console]::In.ReadLine(); ConvertTo-SecureString -String $value -AsPlainText -Force | ConvertFrom-SecureString",
        store.SettingsPath, passcode);
    defaults.ProtectedPasscode = legacyCipher.Trim();
    File.WriteAllText(store.SettingsPath, JsonSerializer.Serialize(defaults, MarketJson.Options));
    Check(store.RestorePasscode(store.Load()) == passcode, "Native code could not decrypt the PowerShell saved passcode.");
    defaults.SavePasscode = false;
    store.Save(defaults, passcode);
    Check(store.Load().ProtectedPasscode == "", "Opt-out did not remove the encrypted passcode.");
    var saved = File.ReadAllText(store.SettingsPath);
    defaults.DownloadPath = "relative-path";
    var rejected = false;
    try { store.Save(defaults, passcode); }
    catch (InvalidDataException) { rejected = true; }
    Check(rejected && File.ReadAllText(store.SettingsPath) == saved, "Invalid input overwrote valid settings.");
    defaults.DownloadPath = Path.Combine(root, "downloads");
    defaults.SavePasscode = true;
    defaults.ProtectedPasscode = "invalid-cipher";
    rejected = false;
    try { store.RestorePasscode(defaults); }
    catch (Exception exception) when (exception is FormatException or CryptographicException) { rejected = true; }
    Check(rejected, "Invalid ciphertext was silently accepted.");
    Console.WriteLine("PASS: default-off settings, DPAPI compatibility in both directions, opt-out removal, and invalid settings protection");

    var moduleDirectory = Path.GetDirectoryName(defaults.ModulePath)!;
    Directory.CreateDirectory(moduleDirectory);
    File.WriteAllText(defaults.ModulePath, "@{ ModuleVersion = '9.8.7'; RootModule = 'DeployR.Utility.psm1' }");
    File.WriteAllText(Path.Combine(moduleDirectory, "DeployR.Utility.psm1"), """
        $script:authenticated = $false
        function Connect-DeployR {
            [CmdletBinding()] param($Url, $Passcode)
            if ($Url -eq 'https://exit.test:7281') { [Environment]::Exit(7) }
            if ($Url -eq 'https://waiting.test:7281') {
                Set-Content -LiteralPath "$env:MARKET_NATIVE_TEST_LOG.waiting" -Value 'waiting'
                Start-Sleep -Seconds 120
            }
            if ($Url -ne 'https://example.test:7281' -or $Passcode -ne 'fixture-native-passcode') { throw 'Fixture authentication rejected.' }
            Add-Content -LiteralPath $env:MARKET_NATIVE_TEST_LOG -Value 'connect'
            $script:authenticated = $true
        }
        function Get-DeployRMetadata {
            [CmdletBinding()] param($Type)
            if (-not $script:authenticated) { throw 'Authentication was lost.' }
            if (Test-Path -LiteralPath "$env:MARKET_NATIVE_TEST_LOG.expired") { throw 'Fixture session expired.' }
        }
        """);
    var pwsh = Environment.GetEnvironmentVariable("PATH")!.Split(Path.PathSeparator)
        .Select(path => Path.Combine(path, "pwsh.exe")).First(File.Exists);
    var clientAssembly = Path.Combine(root, "TwoPint.DeployR.ClientEngine.dll");
    File.Copy(pwsh, clientAssembly);
    var version = FileVersionInfo.GetVersionInfo(clientAssembly);
    var expectedClient = $"{version.FileMajorPart}.{version.FileMinorPart}.{version.FileBuildPart}.{version.FilePrivatePart}";
    var workerPath = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, @"..\..\..\..\..\MarketWorker.ps1"));
    using var worker = new WorkerSession(workerPath, store.DataRoot);
    var progress = new Progress<string>(_ => { });
    var info = await worker.RunAsync("ClientInfo", new { defaults.ModulePath }, "", true, progress, CancellationToken.None);
    Check(info.Completion.Success && info.Result!["clientVersion"]!.GetValue<string>() == expectedClient &&
        info.Result["moduleVersion"]!.GetValue<string>() == "9.8.7", "Native client version was not read from the assembly file.");
    var request = new { defaults.Server, defaults.ModulePath };
    var first = await worker.RunAsync("Connect", request, passcode, true, progress, CancellationToken.None);
    var second = await worker.RunAsync("Connect", request, "", false, progress, CancellationToken.None);
    Check(first.Completion.Success && second.Completion.Success && File.ReadAllLines(log).Length == 1, "The native bridge did not reuse the authenticated process.");
    foreach (var file in Directory.EnumerateFiles(Path.Combine(store.DataRoot, "Runs"), "*", SearchOption.AllDirectories))
        Check(!File.ReadAllText(file).Contains(passcode), "The bridge persisted a plaintext passcode in operation files.");
    File.WriteAllText(log + ".expired", "");
    var expired = await worker.RunAsync("Connect", request, "", false, progress, CancellationToken.None);
    Check(!expired.Completion.Success && expired.Completion.Connection is null && File.ReadAllLines(log).Length == 1, "An expired session silently reauthenticated.");
    File.Delete(log + ".expired");
    var reconnected = await worker.RunAsync("Connect", request, passcode, false, progress, CancellationToken.None);
    Check(reconnected.Completion.Success && File.ReadAllLines(log).Length == 2, "Explicit reconnection did not recover.");
    Console.WriteLine("PASS: real worker pipe protocol, local file versions, authentication reuse, secret-free operation files, and expired-session recovery");

    using var cancellation = new CancellationTokenSource();
    var pending = worker.RunAsync("Connect", new { server = "https://waiting.test:7281", defaults.ModulePath },
        "", false, progress, cancellation.Token);
    for (var i = 0; i < 100 && !File.Exists(log + ".waiting"); i++) await Task.Delay(100);
    Check(File.Exists(log + ".waiting"), "The simulated sign-in did not start.");
    cancellation.Cancel();
    rejected = false;
    try { await pending; }
    catch (OperationCanceledException) { rejected = true; }
    worker.Stop();
    Check(rejected, "Pending sign-in could not be cancelled.");
    var recovered = await worker.RunAsync("Connect", request, passcode, false, progress, CancellationToken.None);
    Check(recovered.Completion.Success, "Cancelled workers could not reconnect.");
    rejected = false;
    try
    {
        await worker.RunAsync("Connect", new { server = "https://exit.test:7281", defaults.ModulePath },
            "", false, progress, CancellationToken.None);
    }
    catch (WorkerUnavailableException) { rejected = true; }
    Check(rejected, "An unexpected worker exit was reported as success.");
    recovered = await worker.RunAsync("Connect", request, passcode, false, progress, CancellationToken.None);
    Check(recovered.Completion.Success, "An exited worker could not be replaced.");
    Console.WriteLine("PASS: cancellation during sign-in, explicit reconnect, worker-exit detection and recovery");
}
finally
{
    Environment.SetEnvironmentVariable("MARKET_NATIVE_TEST_LOG", oldLog);
    Directory.Delete(root, recursive: true);
}

static void Check(bool condition, string message)
{
    if (!condition) throw new InvalidOperationException(message);
}

static async Task<string> PowerShellAsync(string script, string settingsPath, string input = "")
{
    var info = new ProcessStartInfo("pwsh.exe")
    {
        UseShellExecute = false, CreateNoWindow = true,
        RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true
    };
    info.Environment["MARKET_TEST_SETTINGS"] = settingsPath;
    foreach (var argument in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script }) info.ArgumentList.Add(argument);
    using var process = Process.Start(info) ?? throw new IOException("Could not start the test PowerShell process.");
    var output = process.StandardOutput.ReadToEndAsync();
    var error = process.StandardError.ReadToEndAsync();
    await process.StandardInput.WriteLineAsync(input);
    process.StandardInput.Close();
    await process.WaitForExitAsync();
    if (process.ExitCode != 0) throw new IOException(await error);
    return await output;
}
