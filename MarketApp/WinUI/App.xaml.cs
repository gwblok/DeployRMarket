using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;

namespace DeployRMarket;

public partial class App : Application
{
    private MainWindow? window;
    private readonly List<string> startupResourceFailures = [];

    public App()
    {
        InitializeComponent();
        DebugSettings.IsXamlResourceReferenceTracingEnabled = true;
        DebugSettings.XamlResourceReferenceFailed += (_, args) =>
        {
            if (startupResourceFailures.Count < 100) startupResourceFailures.Add(args.Message);
        };
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        try
        {
            window = new MainWindow();
            window.Activate();
            DebugSettings.IsXamlResourceReferenceTracingEnabled = false;
        }
        catch (Exception exception)
        {
            MessageBoxW(0, $"DeployR Market could not start.\n\n{exception}\n\n{string.Join("\n", startupResourceFailures.TakeLast(10))}", "DeployR Market", 0x10);
            Exit();
        }
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int MessageBoxW(nint owner, string text, string caption, uint type);
}
