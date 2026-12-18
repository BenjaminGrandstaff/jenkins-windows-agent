# Windows build agent for Jenkins

Templates, not yet tested. Edit the values marked `EDIT` in each file first.

1. **Create the VM (Fedora host):** download a Windows ISO to the path set in
   `1-create-vm.sh`, then run `./1-create-vm.sh`. If the VM shuts off at the
   first reboot during Windows setup, start it again in virt-manager.
2. **Open the Jenkins port**, only if Jenkins runs on this same host. Use port 80
   when Jenkins runs in k3s from `k3s-jenkins`, or 8080 for a plain install:

       sudo firewall-cmd --permanent --zone=libvirt --add-port=80/tcp
       sudo firewall-cmd --reload

   With `k3s-jenkins`, Jenkins answers only to the name `jenkins.localhost`. Inside
   the VM, point that name at the host, then pass
   `-JenkinsUrl http://jenkins.localhost/` to `3-install-agent.ps1`:

       Add-Content C:\Windows\System32\drivers\etc\hosts "`n192.168.122.1 jenkins.localhost"

3. **Add the node in Jenkins:** Manage Jenkins > Nodes > New Node > Permanent Agent
   - Name: `win-jenkins`
   - Remote root directory: `C:\jenkins`
   - Labels: `windows`
   - Launch method: Launch agent by connecting it to the controller
   - WebSocket: checked

   Save, then open the node and copy its secret.
4. **Set up Windows:** copy the two `.ps1` files into the VM. In an Administrator
   PowerShell:

       Set-ExecutionPolicy -Scope Process Bypass
       .\2-install-tools.ps1

   Then in a **new** Administrator PowerShell:

       Set-ExecutionPolicy -Scope Process Bypass
       .\3-install-agent.ps1 -JenkinsUrl http://YOUR_JENKINS:8080/

5. **Use it:** copy `Jenkinsfile` into your project and edit the build commands.

Notes
- `2-install-tools.ps1` needs winget, which some Windows Server versions lack.
  Install the JDK and Git by hand there.
- The service runs as LocalSystem, so install build tools machine-wide.
