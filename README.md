# Windows build VMs for Jenkins

Gives each Jenkins build that asks for the `windows` label its own new Windows 11 VM,
the way the Kubernetes plugin gives each Linux build its own pod. The VM is deleted when
the build ends, so every build starts clean. Up to `MAX_VMS` run at once, as memory
allows; further builds wait in the queue.

Written for a Fedora host running Jenkins in k3s, installed by
[k3s-jenkins](https://github.com/BenjaminGrandstaff/k3s-jenkins). A prototype: the
Windows 11 Enterprise evaluation it uses expires after 90 days.

| File | Purpose |
|---|---|
| `build-base-image.sh` | Builds the base image, unattended, from a Windows 11 ISO |
| `image/` | The install answers, the tools install, and the agent start-up script |
| `install-scaler.sh` | Installs the `win-agent-scaler` service |
| `scaler/` | The service, its settings and its systemd unit |
| `example/` | A small CMake project, built with MSVC on two VMs at once |

## How it works

1. **The base image** (`/var/lib/libvirt/images/win-jenkins/base.qcow2`) is Windows 11
   with Java 21, Git, CMake and Visual Studio Build Tools (Microsoft's C++ compiler,
   without the editor). A start-up task, `agent-boot.ps1`, waits to be told which
   Jenkins node it is.
2. **`win-agent-scaler`** checks the Jenkins queue every 5 seconds. For each build
   waiting for `windows`, it creates a Jenkins node named `winvm-XXXXXX`, and a VM whose
   disk is a thin copy-on-write layer over the base image. It passes the node's name and
   secret to the VM as SMBIOS OEM strings.
3. **The VM** boots in about a minute, connects to Jenkins over WebSocket, and runs the
   build. When the build starts, the node stops taking more, so it runs only one.
4. **When the build ends**, the scaler deletes the node, the VM and its disk layer. It also
   deletes VMs that never connect (15 minutes), or that sit idle with nothing queued
   (5 minutes).

## Set up

Needs the `@virtualization` packages, libvirt's `default` network, and port 80 open to
it: `sudo firewall-cmd --permanent --zone=libvirt --add-port=80/tcp && sudo firewall-cmd --reload`.

1. **Get the ISO.** Download Windows 11 Enterprise (ISO, 64-bit, English) from the
   [Microsoft Evaluation Center](https://www.microsoft.com/evalcenter/evaluate-windows-11-enterprise).
2. **Build the base image**, about an hour, unattended:

       ./build-base-image.sh ~/Downloads/YOUR_WINDOWS_11.iso

   The password of the VM's `builder` account is saved in
   `~/.config/jenkins-windows-agent/builder-password`.
3. **Install the scaler:** `./install-scaler.sh`, then watch it with
   `journalctl -u win-agent-scaler -f`. Settings are in `/etc/win-agent-scaler.env`.

To rebuild the base image, for example after the evaluation expires: stop the scaler,
delete `base.qcow2`, build again, and start the scaler.

## Use it

In a Jenkinsfile, ask for the label. Each `agent` gets its own VM:

```groovy
stage('Build') {
  agent { label 'windows' }
  steps { bat 'cmake -S . -B build -G "Visual Studio 17 2022" -A x64 && cmake --build build --config Release' }
}
```

The example runs with the k3s-jenkins job `windows-cpp-demo`, which builds
`example/Jenkinsfile`: a Release and a Debug build at once, on two VMs.

## Debugging

- `sudo python3 /opt/win-agent-scaler/win-agent-scaler.py status` shows the queue, the
  nodes and the VMs.
- To see a build VM's screen: `virt-manager --connect qemu:///system`. Inside it,
  `C:\jenkins-agent\boot.log` is the agent's log. While the base image is being built,
  `C:\provision.log` is the tools install log.
- Builds run as SYSTEM, in `C:\jenkins`.
