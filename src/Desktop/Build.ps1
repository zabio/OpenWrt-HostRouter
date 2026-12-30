[CmdletBinding()]
param([switch]$Preview)
$ErrorActionPreference = 'Stop'

# Use the .NET Framework compiler and WPF assemblies included in x64 Windows.
$framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$compiler = Join-Path $framework 'csc.exe'
if (-not (Test-Path -LiteralPath $compiler -PathType Leaf)) {
    throw 'The x64 .NET Framework 4.8 compiler is required.'
}
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$output = Join-Path $root 'build'
[void][IO.Directory]::CreateDirectory($output)
$app = Join-Path $output 'OpenWrtRouter.exe'
$common = @(
    '/nologo', '/codepage:65001', '/platform:x64', '/optimize+', '/debug-',
    '/win32icon:Router.ico', '/win32manifest:App.manifest',
    '/resource:Main.xaml,Main.xaml', '/resource:Settings.xaml,Settings.xaml',
    '/resource:Flags.dat,Flags.dat', '/resource:Brands\LICENSE.txt,brand.license',
    '/resource:Brands\light\openai.png,brand.api', '/resource:Brands\dark\openai.png,brand.chatgpt',
    '/resource:Brands\light\claude-color.png,brand.claude', '/resource:Brands\light\grok.png,brand.grok',
    '/resource:Brands\light\perplexity-color.png,brand.perplexity',
    '/r:System.Xaml.dll', '/r:System.Windows.Forms.dll', '/r:System.Drawing.dll',
    '/r:System.Core.dll', '/r:Microsoft.CSharp.dll', '/r:System.Web.Extensions.dll',
    "/r:$framework\WPF\WindowsBase.dll", "/r:$framework\WPF\PresentationFramework.dll",
    "/r:$framework\WPF\PresentationCore.dll",
    'MachineProfile.cs', 'Network.cs', 'Desktop.cs', 'Startup.cs',
    'LineTest.cs', 'ServiceExits.cs', 'Preferences.cs', 'Settings.cs'
)

Push-Location -LiteralPath $PSScriptRoot
try {
    & $compiler '/target:winexe' "/out:$app" @common
    if ($LASTEXITCODE -ne 0) { throw 'Desktop build failed.' }
    if ($Preview) {
        # Only the preview executable is run. Both entry points are selected at compile time.
        $test = Join-Path $output 'Preview.exe'
        & $compiler '/target:exe' '/define:TESTING' "/out:$test" @common 'Preview.cs'
        if ($LASTEXITCODE -ne 0) { throw 'Preview build failed.' }
        & $test
        if ($LASTEXITCODE -ne 0) { throw 'Offline preview tests failed.' }
        foreach ($file in 'active.png', 'startup.png', 'settings.png', 'sites.png', 'subnet.png') {
            $image = Join-Path $output ('preview\' + $file)
            if (-not (Test-Path -LiteralPath $image -PathType Leaf)) { throw "Missing preview: $file" }
        }
    }
    Get-Item -LiteralPath $app
} finally {
    Pop-Location
}
