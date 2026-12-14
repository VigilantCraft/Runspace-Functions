# Runspace-Functions

Lightweight PowerShell helpers for running script blocks in parallel using Runspace Pools.

## Requirements

- Windows PowerShell 5.1 or PowerShell 7+
- The `-SnapIns` parameter is Windows PowerShell 5.1 only

## Install

No install needed — load the script:

```powershell
# dot-source ...
. ./Runspace-Functions.ps1

# ... or import as a module
Import-Module ./Runspace-Functions.ps1
```

## Usage

```powershell
# 1. Create a pool (1-15 threads by default)
$pool = New-RunspacePool -MaxRunspaces 10

$scriptBlock = {
    param($ComputerName)
    Get-WmiObject -Class Win32_OperatingSystem -ComputerName $ComputerName
    
}
# 2. Queue jobs
foreach ($computer in 'PC01', 'PC02', 'PC03') {
    $job = @{
        JobName      = 'Inventory'
        ScriptBlock  = $scriptBlock
        RunspacePool = $pool
        Parameters   = @{ ComputerName = $computer }
    }
    New-RunspaceJob @job
}

# 3. Check status and collect results
Show-RunspaceJob
$results = Receive-RunspaceJob -Wait

# 4. Clean up
Clear-RunspaceJob
```

## Commands

| Command             | Description                           |
| ------------------- | ------------------------------------- |
| `New-RunspacePool`    | Create and open a runspace pool     |
| `New-RunspaceJob`     | Queue a script block in a pool      |
| `Receive-RunspaceJob` | Collect results from finished jobs  |
| `Show-RunspaceJob`    | Show the status of queued jobs      |
| `Clear-RunspaceJob`   | Dispose queued jobs and reset state |

## Templates

Example scripts demonstrating how to use `Runspace-Functions.ps1` across different concurrency and result-collection patterns are located in the [`templates`](./templates) directory:

| File | Description |
| :--- | :--- |
| [`basic-template.ps1`](./templates/basic-template.ps1) | Minimal runspace pool setup for executing a scriptblock across a target list and collecting output sequentially via `List[string]`. |
| [`advanced-template.ps1`](./templates/advanced-template.ps1) | Injects custom functions and variables into the runspace pool with throttling (`-MaxRunspaces`) and sequential `List[string]` collection. |
| [`synchronized-template.ps1`](./templates/synchronized-template.ps1) | Passes a thread-safe `[hashtable]::Synchronized` into the runspace pool so each worker writes its result directly to shared memory by key. |

## Notes

- Job state lives in the script's own scope and resets when the script is re-loaded.
- Run `Get-Help <command> -Full` for full documentation of every parameter.

## License

Released under the [Apache License 2.0](LICENSE). Original functions by [Øyvind Kallstad](https://gist.github.com/gravejester/b16bab17b80619f2b964).
