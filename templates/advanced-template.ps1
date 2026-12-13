# Advanced Script Template for Runspace Jobs against an array of computers with parameters, functions, variables
# This is just an example to show the basic layout of a script using the Runspace functions
# If you are creating a script to be run in production, please add logging and error handling
# Also consider writing it to support parameters for input instead of hardcoding it like in this example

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

# code to run in each runspace
$code = {
    Param([string]$ComputerName)

    # Simulate random execution time (1 to 2 seconds)
    Start-Sleep -Seconds (Get-Random -Minimum 1 -Maximum 3)

    # Both the function and variable are available in the runspace because they were added to the runspace pool
    "$greetingPrefix $(Get-TestGreeting -Name $ComputerName)"
}

# define variables and functions to pass to the runspace pool
$greetingPrefix = '>>'
function Get-TestGreeting { param($Name) "Hello, $Name!" }

# create new runspace pool
$thisRunspacePool = New-RunspacePool -Functions 'Get-TestGreeting' -Variables 'greetingPrefix' -MaxRunspaces 4

# define a generic string list for fast sequential additions
$results = [System.Collections.Generic.List[string]]::new()

# iterate through each computer and create new runspace jobs
# also run Receive-RunspaceJob to collect any already finished jobs
foreach ($computer in $computers) {
    New-RunspaceJob -RunspacePool $thisRunspacePool -ScriptBlock $code -Parameters @{ ComputerName = $computer }

    $completed = Receive-RunspaceJob
    if ($null -ne $completed) {
        $results.AddRange([string[]]$completed)
    }
}

# if any jobs left, wait until all jobs are finished, or timeout is reached
if (Show-RunspaceJob) {
    $remaining = Receive-RunspaceJob -Wait -TimeOut $timeout
    if ($null -ne $remaining) {
        $results.AddRange([string[]]$remaining)
    }
}

# cleanup the runspace jobs and pool
Clear-RunspaceJob

Write-Output $results
