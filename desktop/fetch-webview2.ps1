param([string]$PackagePath)

$ErrorActionPreference = 'Stop'
$packageUrl = 'https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/1.0.4258.31/microsoft.web.webview2.1.0.4258.31.nupkg'
$packageSha256 = '56f7f4b8bf9aee4b8efefbbdd4f67d5f74ebd1b100ed0806da71bf76af481aa9'
$entryHashes = @{
    'lib/net462/Microsoft.Web.WebView2.Core.dll' = 'd60e6e94245078cb56e44ebd5f360dc04bf18e460136be93bfc4cfca43b98505'
    'runtimes/win-x64/native/WebView2Loader.dll' = '3426dcc55fdfb8b5e7ac623cf33b4ccf283fbf68a0c5a65bddfdb4d749a8abee'
}
$vendor = Join-Path $PSScriptRoot 'vendor/WebView2'

# Serialize cache repair and publication within this checkout.
$sha256 = [Security.Cryptography.SHA256]::Create()
try {
    $cacheId = [BitConverter]::ToString($sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($vendor.ToUpperInvariant())))
} finally {
    $sha256.Dispose()
}
$mutex = [Threading.Mutex]::new($false, "Quorilo-WebView2-$cacheId")
$locked = $false
try {
    try {
        $locked = $mutex.WaitOne()
    } catch [Threading.AbandonedMutexException] {
        $locked = $true
    }
    $missing = @()
    foreach ($entryPath in $entryHashes.Keys) {
        $target = Join-Path $vendor ([IO.Path]::GetFileName($entryPath))
        if (Test-Path -LiteralPath $target -PathType Leaf) {
            if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -eq $entryHashes[$entryPath]) {
                continue
            }
            Remove-Item -LiteralPath $target -Force
        }
        $missing += $entryPath
    }
    if ($missing.Count -eq 0) { return }

    $stage = Join-Path $vendor ('.fetch-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($stage)
    $download = Join-Path $stage 'WebView2.nupkg'
    try {
        if (-not $PackagePath) {
            $previousProtocol = [Net.ServicePointManager]::SecurityProtocol
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                $requestOptions = @{}
                if ($PSVersionTable.PSEdition -eq 'Core') { $requestOptions['SslProtocol'] = 'Tls12' }
                Invoke-WebRequest -UseBasicParsing -Uri $packageUrl -OutFile $download @requestOptions
            } finally {
                [Net.ServicePointManager]::SecurityProtocol = $previousProtocol
            }
            $PackagePath = $download
        }

        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $package = [IO.File]::OpenRead((Resolve-Path -LiteralPath $PackagePath).ProviderPath)
        try {
            if ((Get-FileHash -InputStream $package -Algorithm SHA256).Hash -ne $packageSha256) {
                throw 'WebView2 NuGet package SHA-256 mismatch.'
            }
            $package.Position = 0
            $zip = [IO.Compression.ZipArchive]::new($package, [IO.Compression.ZipArchiveMode]::Read, $true)
            try {
                foreach ($entryPath in $entryHashes.Keys) {
                    $entry = $zip.GetEntry($entryPath)
                    if ($null -eq $entry) { throw "Missing WebView2 package entry: $entryPath" }
                    $stagedFile = Join-Path $stage ([IO.Path]::GetFileName($entryPath))
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $stagedFile)
                    if ((Get-FileHash -LiteralPath $stagedFile -Algorithm SHA256).Hash -ne $entryHashes[$entryPath]) {
                        throw "WebView2 DLL SHA-256 mismatch: $entryPath"
                    }
                }
            } finally {
                $zip.Dispose()
            }
        } finally {
            $package.Dispose()
        }

        foreach ($entryPath in $missing) {
            $name = [IO.Path]::GetFileName($entryPath)
            [IO.File]::Move((Join-Path $stage $name), (Join-Path $vendor $name))
        }
    } finally {
        [IO.File]::Delete($download)
        foreach ($entryPath in $entryHashes.Keys) {
            [IO.File]::Delete((Join-Path $stage ([IO.Path]::GetFileName($entryPath))))
        }
        [IO.Directory]::Delete($stage)
    }
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
