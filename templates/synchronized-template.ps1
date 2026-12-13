# Synchronized Hashtable Template for Runspace Jobs
# Collects results directly inside each runspace using thread-safe shared memory

. ./Runspace-Functions.ps1

#region verify that runspace functions are present
$missingFunctions = $false
$functions = @(
    'New-RunspacePool'
    'New-RunspaceJob'
    'Show-RunspaceJob'
    'Receive-RunspaceJob'
    'Clear-RunspaceJob'
)
foreach ($function in $functions) {
    if (-not (Test-Path -LiteralPath "function:$function")) {
        $missingFunctions = $true
        Write-Warning "$function not found"
    }
}

if ($missingFunctions) {
    return
}
#endregion

# computers to run against
$computers = 1..30 | ForEach-Object { "computer{0:D2}" -f $_ }

# define timeout for Receive-RunspaceJob (in seconds)
$timeout = 30

# create a thread-safe synchronized hashtable to store results by ComputerName
$syncHash = [hashtable]::Synchronized(@{})

# code to run in each runspace
$code = {
    Param([string]$ComputerName)

    # Simulate random execution time (1 to 2 seconds)
    Start-Sleep -Seconds (Get-Random -Minimum 1 -Maximum 3)

    # Write directly to the shared synchronized hashtable
    $syncHash[$ComputerName] = ">> Hello, $ComputerName!"
}

# create new runspace pool and inject $syncHash into every runspace's session state
$thisRunspacePool = New-RunspacePool -Variables 'syncHash' -MaxRunspaces 4

# queue all runspace jobs
foreach ($computer in $computers) {
    New-RunspaceJob -RunspacePool $thisRunspacePool -ScriptBlock $code -Parameters @{ ComputerName = $computer }
}

# wait for all jobs to complete (discard pipeline output since results are stored in $syncHash)
if (Show-RunspaceJob) {
    Receive-RunspaceJob -Wait -TimeOut $timeout | Out-Null
}

# cleanup the runspace jobs and pool
Clear-RunspaceJob

# output results sorted by computer name
$syncHash.GetEnumerator() | Sort-Object Name | ForEach-Object { $_.Value }
