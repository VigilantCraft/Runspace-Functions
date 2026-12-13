#requires -Version 5.1

<#
    Runspace-Functions.ps1

    Lightweight helpers for running PowerShell code in parallel using
    runspace pools.

    Commands:
        New-RunspacePool     Create and open a runspace pool
        New-RunspaceJob      Queue a script block for execution in a pool
        Receive-RunspaceJob  Collect results from finished jobs
        Show-RunspaceJob     Show the status of queued jobs
        Clear-RunspaceJob    Dispose queued jobs and reset the job state
#>

# Job state. Lives in the script scope (global when dot-sourced from the
# console, module scope when imported with Import-Module) and is reset when
# this file is re-loaded. Use Clear-RunspaceJob to reset it manually.
$script:Runspaces = [System.Collections.Generic.List[object]]::new()
[int]$script:RunspaceCounter = 0

function New-RunspacePool {
    <#
        .SYNOPSIS
            Create a new runspace pool.

        .DESCRIPTION
            Creates and opens a runspace pool that can execute runspace jobs
            in parallel. Optionally preload the pool's initial session state
            with snapins, modules, functions and variables.

        .PARAMETER MinRunspaces
            Minimum number of concurrent threads handled by the pool.
            Must be less than or equal to MaxRunspaces. Default is 1.

        .PARAMETER MaxRunspaces
            Maximum number of concurrent threads handled by the pool.
            Default is 15.

        .PARAMETER MTA
            Set the apartment state of the pool to MTA. Windows PowerShell
            defaults to STA; PowerShell 7+ always runs MTA.

        .PARAMETER SnapIns
            Names of PSSnapIns to load into the pool's initial session state.
            PSSnapIns are only supported in Windows PowerShell 5.1.

        .PARAMETER Modules
            Names of PowerShell modules to load into the pool's initial
            session state.

        .PARAMETER Functions
            Names of functions, defined in the current session, to make
            available inside the pool.

        .PARAMETER Variables
            Names of variables, defined in the current session, to make
            available inside the pool.

        .EXAMPLE
            $pool = New-RunspacePool

            Create a pool with default settings (1-15 threads).

        .EXAMPLE
            $pool = New-RunspacePool -MinRunspaces 2 -MaxRunspaces 10 -Modules 'ActiveDirectory' -Functions 'Get-Inventory'

            Create a pool of 2-10 threads with the ActiveDirectory module and
            a custom function available to the jobs.

        .OUTPUTS
            System.Management.Automation.Runspaces.RunspacePool

        .NOTES
            Name:    New-RunspacePool
            Author:  VigilantCraft (based on the original by Øyvind Kallstad)
            Date:    2026-12-13
            Version: 2.0.0
            Link:    https://github.com/VigilantCraft/Runspace-Functions
    #>

    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([System.Management.Automation.Runspaces.RunspacePool])]
    param(
        # Minimum number of concurrent threads handled by the pool. Default: 1.
        [ValidateRange(1, [int]::MaxValue)]
        [int]$MinRunspaces = 1,

        # Maximum number of concurrent threads handled by the pool. Default: 15.
        [ValidateRange(1, [int]::MaxValue)]
        [int]$MaxRunspaces = 15,

        # Set the apartment state of the pool to MTA.
        [switch]$MTA,

        # PSSnapIns (Windows PowerShell 5.1 only) to load into the pool.
        [string[]]$SnapIns,

        # Modules to load into the pool.
        [string[]]$Modules,

        # Functions from the current session to make available in the pool.
        [string[]]$Functions,

        # Variables from the current session to make available in the pool.
        [string[]]$Variables
    )

    if ($MinRunspaces -gt $MaxRunspaces) {
        Write-Error -Message "MinRunspaces ($MinRunspaces) cannot be greater than MaxRunspaces ($MaxRunspaces)." -Category InvalidArgument -ErrorAction Stop
    }

    if (-not $PSCmdlet.ShouldProcess('runspace pool', 'Create')) {
        return
    }

    # create the initial session state
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()

    # add any snapins to the session state (Windows PowerShell 5.1 only)
    if ($SnapIns) {
        if ($PSVersionTable.PSEdition -eq 'Core') {
            Write-Warning 'The SnapIns parameter is ignored: PSSnapIns are only supported in Windows PowerShell 5.1.'
        }
        else {
            foreach ($snapInName in $SnapIns) {
                try {
                    $null = $iss.ImportPSSnapIn($snapInName, [ref]'')
                    Write-Verbose "Imported snap-in '$($snapInName)' to the initial session state."
                }
                catch {
                    Write-Warning "Could not import snap-in '$($snapInName)': $($_.Exception.Message)"
                }
            }
        }
    }

    # add any modules to the session state
    foreach ($moduleName in $Modules) {
        try {
            $null = $iss.ImportPSModule($moduleName)
            Write-Verbose "Imported module '$($moduleName)' to the initial session state."
        }
        catch {
            Write-Warning "Could not import module '$($moduleName)': $($_.Exception.Message)"
        }
    }

    # add any functions to the session state
    foreach ($functionName in $Functions) {
        try {
            $function = Get-Command -Name $functionName -CommandType Function -ErrorAction Stop
            $null = $iss.Commands.Add([System.Management.Automation.Runspaces.SessionStateFunctionEntry]::new($function.Name, $function.ScriptBlock))
            Write-Verbose "Imported function '$($functionName)' to the initial session state."
        }
        catch {
            Write-Warning "Could not import function '$($functionName)': $($_.Exception.Message)"
        }
    }

    # add any variables to the session state
    foreach ($variableName in $Variables) {
        try {
            $variable = Get-Variable -Name $variableName -ErrorAction Stop
            $null = $iss.Variables.Add([System.Management.Automation.Runspaces.SessionStateVariableEntry]::new($variable.Name, $variable.Value, ''))
            Write-Verbose "Imported variable '$($variableName)' to the initial session state."
        }
        catch {
            Write-Warning "Could not import variable '$($variableName)': $($_.Exception.Message)"
        }
    }

    # create, configure and open the runspace pool
    $runspacePool = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspacePool($MinRunspaces, $MaxRunspaces, $iss, $Host)
    if ($MTA) {
        $runspacePool.ApartmentState = 'MTA'
    }
    $runspacePool.Open()
    Write-Verbose "Created and opened runspace pool ($MinRunspaces-$MaxRunspaces threads)."

    $runspacePool
}

function New-RunspaceJob {
    <#
        .SYNOPSIS
            Queue a script block for execution in a runspace pool.

        .DESCRIPTION
            Creates a new runspace job bound to a runspace pool and starts it
            asynchronously. The job is registered in the script's job state.
            Use Show-RunspaceJob to check the status and Receive-RunspaceJob
            to collect the results.

        .PARAMETER JobName
            Optional friendly name used to filter the job in
            Receive-RunspaceJob and Show-RunspaceJob.

        .PARAMETER ScriptBlock
            The code to execute. Declare the parameters you pass with the
            Parameters parameter in a param() block inside the script block.

        .PARAMETER RunspacePool
            An open runspace pool, created with New-RunspacePool, that will
            handle the job.

        .PARAMETER Parameters
            Hashtable of parameters passed to the script block. The keys must
            match the parameter names declared in the script block.

        .EXAMPLE
            $pool = New-RunspacePool -MaxRunspaces 10
            foreach ($computer in 'PC01', 'PC02', 'PC03') {
                New-RunspaceJob -JobName 'Inventory' -ScriptBlock { param($ComputerName) Get-CimInstance Win32_OperatingSystem -ComputerName $ComputerName } -RunspacePool $pool -Parameters @{ ComputerName = $computer }
            }

            Queue three jobs that run in parallel.

        .NOTES
            Name:    New-RunspaceJob
            Author:  VigilantCraft (based on the original by Øyvind Kallstad)
            Date:    2026-12-13
            Version: 2.0.0
            Link:    https://github.com/VigilantCraft/Runspace-Functions
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        # Friendly name of the job, used to filter in Receive-RunspaceJob and Show-RunspaceJob.
        [string]$JobName,

        # The code to execute in the runspace.
        [Parameter(Mandatory)]
        [scriptblock]$ScriptBlock,

        # Open runspace pool, created with New-RunspacePool, that will handle the job.
        [Parameter(Mandatory)]
        [System.Management.Automation.Runspaces.RunspacePool]$RunspacePool,

        # Parameters passed to the script block. Keys must match its param() names.
        [hashtable]$Parameters
    )

    $script:RunspaceCounter++

    if (-not $PSCmdlet.ShouldProcess("runspace job #$($script:RunspaceCounter)", 'Queue')) {
        return
    }

    # create a new PowerShell instance and bind it to the runspace pool
    $powerShell = [System.Management.Automation.PowerShell]::Create()
    $powerShell.RunspacePool = $RunspacePool
    $null = $powerShell.AddScript($ScriptBlock)

    # add any parameters to the script block
    if ($Parameters) {
        foreach ($pair in $Parameters.GetEnumerator()) {
            $null = $powerShell.AddParameter($pair.Key, $pair.Value)
        }
    }

    # start the job asynchronously and register it in the job state
    $script:Runspaces.Add(@{
        JobName      = $JobName
        ID           = $script:RunspaceCounter
        InvokeHandle = $powerShell.BeginInvoke()
        PowerShell   = $powerShell
    })

    Write-Verbose "Started runspace job '$($JobName)' (ID: $($script:RunspaceCounter))."
}

function Receive-RunspaceJob {
    <#
        .SYNOPSIS
            Receive results from completed runspace jobs.

        .DESCRIPTION
            Checks the queued runspace jobs for completion, writes any job
            errors to the error stream, returns the job output and disposes
            the finished jobs. Without the Wait switch it makes a single
            pass; with the Wait switch it keeps checking until all matching
            jobs have finished or the timeout is reached.

        .PARAMETER JobName
            Only receive results from jobs with this name.

        .PARAMETER ID
            Only receive results from the job with this ID.

        .PARAMETER Wait
            Keep checking until all matching jobs have completed, or the
            timeout is reached.

        .PARAMETER Timeout
            Number of seconds before giving up on the Wait switch.
            Default is 60.

        .EXAMPLE
            Receive-RunspaceJob -Wait

            Wait for all jobs to finish and return all results.

        .EXAMPLE
            Receive-RunspaceJob -JobName 'Inventory' -Wait -Timeout 120

            Wait up to two minutes for the 'Inventory' jobs and return
            their results.

        .OUTPUTS
            The output of the completed jobs.

        .NOTES
            Name:    Receive-RunspaceJob
            Author:  VigilantCraft (based on the original by Øyvind Kallstad)
            Date:    2026-12-13
            Version: 2.0.0
            Link:    https://github.com/VigilantCraft/Runspace-Functions
    #>
    [CmdletBinding()]
    param(
        # Only receive results from jobs with this name.
        [string]$JobName,

        # Only receive results from the job with this ID.
        [ValidateRange(1, [int]::MaxValue)]
        [int]$ID,

        # Wait until all matching jobs are finished or the timeout is reached.
        [switch]$Wait,

        # Seconds to wait before giving up. Default: 60.
        [ValidateRange(1, [int]::MaxValue)]
        [int]$Timeout = 60
    )

    if (-not $script:Runspaces) {
        Write-Warning 'No runspace jobs found. Use New-RunspaceJob to create jobs.'
        return
    }

    $startTime = Get-Date

    do {
        $moreToReceive = $false

        # snapshot the job list so finished jobs can safely be removed while iterating
        foreach ($job in @($script:Runspaces)) {
            if ($JobName -and $job.JobName -ne $JobName) {
                continue
            }
            if ($ID -and $job.ID -ne $ID) {
                continue
            }

            # if the job is finished, write its errors and output to the
            # pipeline and dispose of it
            if ($job.InvokeHandle.IsCompleted) {
                $invocationState = $job.PowerShell.InvocationStateInfo.State
                $invocationReason = $job.PowerShell.InvocationStateInfo.Reason

                # if the job failed, report the terminating error. EndInvoke is
                # skipped here because it would rethrow the same error.
                if ($invocationState -eq 'Failed' -and $invocationReason) {
                    Write-Error -Message "Runspace job '$($job.JobName)' failed: $($invocationReason.Message)" -Category OperationStopped
                }
                else {
                    Write-Output $job.PowerShell.EndInvoke($job.InvokeHandle)
                }

                # surface any non-terminating errors the job produced
                foreach ($jobError in $job.PowerShell.Streams.Error) {
                    Write-Error -ErrorRecord $jobError
                }

                $job.PowerShell.Dispose()
                $null = $script:Runspaces.Remove($job)
                Write-Verbose "Received runspace job '$($job.JobName)' (ID: $($job.ID))."
            }

            # if the invoke handle is still in place, the job is not finished
            elseif ($job.InvokeHandle) {
                $moreToReceive = $true
            }
        }

        # break out of the wait loop if the timeout is exceeded
        if ((New-TimeSpan -Start $startTime).TotalSeconds -ge $Timeout) {
            Write-Verbose 'Timeout reached - stopped receiving.'
            $moreToReceive = $false
        }
    }
    while ($moreToReceive -and $Wait)
}

function Show-RunspaceJob {
    <#
        .SYNOPSIS
            Show the status of the queued runspace jobs.

        .DESCRIPTION
            Lists all runspace jobs that have not been received yet, with
            their name, ID, instance ID, status and error state.

        .PARAMETER JobName
            Only show jobs with this name.

        .EXAMPLE
            Show-RunspaceJob

            List all queued jobs.

        .EXAMPLE
            Show-RunspaceJob -JobName 'Inventory'

            List the queued jobs named 'Inventory'.

        .OUTPUTS
            PSCustomObject with the properties JobName, ID, InstanceId,
            Status, Reason, Completed and HadErrors.

        .NOTES
            Name:    Show-RunspaceJob
            Author:  VigilantCraft (based on the original by Øyvind Kallstad)
            Date:    2026-12-13
            Version: 2.0.0
            Link:    https://github.com/VigilantCraft/Runspace-Functions
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        # Only show jobs with this name.
        [string]$JobName
    )

    foreach ($job in $script:Runspaces) {
        if ($JobName -and $job.JobName -ne $JobName) {
            continue
        }

        [PSCustomObject]@{
            JobName    = $job.JobName
            ID         = $job.ID
            InstanceId = $job.PowerShell.InstanceId
            Status     = $job.PowerShell.InvocationStateInfo.State
            Reason     = $job.PowerShell.InvocationStateInfo.Reason
            Completed  = $job.InvokeHandle.IsCompleted
            HadErrors  = $job.PowerShell.HadErrors
        }
    }
}

function Clear-RunspaceJob {
    <#
        .SYNOPSIS
            Dispose all queued runspace jobs and reset the job state.

        .DESCRIPTION
            Disposes every runspace job that has not been received yet
            (discarding its results), clears the job list and resets the
            job ID counter.

        .EXAMPLE
            Clear-RunspaceJob

            Dispose all queued jobs and reset the job state.

        .EXAMPLE
            Clear-RunspaceJob -WhatIf

            Show what would be disposed without doing anything.

        .NOTES
            Name:    Clear-RunspaceJob
            Author:  VigilantCraft (based on the original by Øyvind Kallstad)
            Date:    2026-12-13
            Version: 2.0.0
            Link:    https://github.com/VigilantCraft/Runspace-Functions
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()

    if (-not $PSCmdlet.ShouldProcess("all queued runspace jobs ($($script:Runspaces.Count))", 'Dispose')) {
        return
    }

    foreach ($job in $script:Runspaces) {
        if ($job.PowerShell) {
            $job.PowerShell.Dispose()
        }
    }
    $script:Runspaces.Clear()
    $script:RunspaceCounter = 0

    Write-Verbose 'Disposed all runspace jobs and reset the job state.'
}