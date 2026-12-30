using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Scena.Windows.Services;
using WinRT;

namespace Scena.Windows;

public static class Program
{
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    private static extern bool AttachConsole(uint dwProcessId);

    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    private static extern IntPtr GetStdHandle(int nStdHandle);

    private const int StdOutputHandle = -11;

    [STAThread]
    public static int Main(string[] args)
    {
        // Execute headless CLI commands BEFORE initializing WinUI 3 / Microsoft.UI.Xaml.dll
        // so --version, --doctor, plugin, and channel --json work cleanly in SSH Session 0 and CI.
        if (CliRunner.IsHeadlessCliInvocation(args))
        {
            if (OperatingSystem.IsWindows())
            {
                IntPtr stdOut = GetStdHandle(StdOutputHandle);
                if (stdOut == IntPtr.Zero || stdOut == new IntPtr(-1))
                {
                    _ = AttachConsole(unchecked((uint)-1));
                }
            }
            return CliRunner.Execute(args, Console.Out, Console.Error);
        }

        if (ProtocolRegistration.HandleCliFlagIfPresent(args))
        {
            return 0;
        }

        ComWrappersSupport.InitializeComWrappers();
        Application.Start(p =>
        {
            var context = new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread());
            System.Threading.SynchronizationContext.SetSynchronizationContext(context);
            new App();
        });
        return Environment.ExitCode;
    }
}
