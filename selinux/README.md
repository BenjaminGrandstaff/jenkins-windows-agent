# SELinux module for win-agent-scaler

The scaler runs as root from systemd (`unconfined_service_t`) and calls `virsh` every few
seconds. Each time, virtqemud reads the caller's `/proc/<pid>/stat` to identify it, and
SELinux denies that, which floods the desktop with setroubleshoot alerts.

`virtqemud_client_proc` allows only that read. Install on a new machine with:

    sudo semodule -i virtqemud_client_proc.pp

Remove with `sudo semodule -r virtqemud_client_proc`.
