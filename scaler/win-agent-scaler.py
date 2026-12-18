#!/usr/bin/env python3
"""Gives each Jenkins build that needs a Windows agent its own new VM, like Kubernetes pods.

It asks Jenkins for the length of its queue every IDLE_POLL_SECONDS; that is one light
request. Only while something is queued or a VM exists does it do the full check every
POLL_SECONDS, which runs a script in Jenkins and lists the VMs. For each build waiting for the label,
it creates a Jenkins node and a VM whose disk is a thin copy of the base image, and the
VM connects to Jenkins as that node. Once the node's build is done, it deletes both.
It starts only as many VMs as MAX_VMS and the free memory allow; other builds wait.

    win-agent-scaler.py          run the loop (the systemd service does this)
    win-agent-scaler.py status   show the queue, the nodes and the VMs once
    win-agent-scaler.py check    create and delete a test node in Jenkins, without a VM

Settings are environment variables; see win-agent-scaler.env.
"""
import base64
import http.cookiejar
import json
import os
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


def setting(name, default):
    return os.environ.get(name, default)


JENKINS_URL = setting("JENKINS_URL", "http://jenkins.localhost/").rstrip("/") + "/"
JENKINS_USER = setting("JENKINS_USER", "admin")
JENKINS_PASSWORD_COMMAND = setting(
    "JENKINS_PASSWORD_COMMAND",
    "/usr/local/bin/k3s kubectl -n jenkins get secret jenkins-admin "
    "-o jsonpath={.data.jenkins-admin-password} | base64 -d",
)
AGENT_JENKINS_URL = setting("AGENT_JENKINS_URL", JENKINS_URL).rstrip("/") + "/"
AGENT_HOSTS = setting("AGENT_HOSTS", "192.168.122.1 jenkins.localhost")
LABEL = setting("LABEL", "windows")
PREFIX = setting("PREFIX", "winvm")
IMAGE_DIR = Path(setting("IMAGE_DIR", "/var/lib/libvirt/images/win-jenkins"))
BASE_IMAGE = IMAGE_DIR / "base.qcow2"
CLONE_DIR = IMAGE_DIR / "clones"
NETWORK = setting("NETWORK", "default")
MAX_VMS = int(setting("MAX_VMS", "4"))
VM_MEMORY_MB = int(setting("VM_MEMORY_MB", "8192"))
VM_VCPUS = int(setting("VM_VCPUS", "4"))
RESERVE_MEMORY_MB = int(setting("RESERVE_MEMORY_MB", "8192"))
BOOT_TIMEOUT = int(setting("BOOT_TIMEOUT_SECONDS", "900"))
IDLE_TIMEOUT = int(setting("IDLE_TIMEOUT_SECONDS", "300"))
POLL_SECONDS = int(setting("POLL_SECONDS", "5"))              # while busy
IDLE_POLL_SECONDS = int(setting("IDLE_POLL_SECONDS", "10"))    # while nothing is happening
FULL_CHECK_SECONDS = 60      # a full check at least this often, to clean up after crashes
LIBVIRT = "qemu:///system"


def log(message):
    print(message, flush=True)


def groovy_str(value):
    return "'" + value.replace("\\", "\\\\").replace("'", "\\'") + "'"


# ---- Jenkins ---------------------------------------------------------------------------

STATUS_SCRIPT = r"""
import jenkins.model.Jenkins
import groovy.json.JsonOutput
def j = Jenkins.get()
def queued = j.queue.items.count { it.assignedLabel?.name == LABEL }
def nodes = j.nodes.findAll { it.nodeName.startsWith(PREFIX + '-') }.collect { n ->
  def c = n.toComputer()
  // One build per VM: once a build starts, the node takes no more
  if (c != null && c.countBusy() > 0 && c.acceptingTasks) { c.setAcceptingTasks(false) }
  [name: n.nodeName, online: c != null && c.online, busy: c == null ? 0 : c.countBusy(),
   used: c != null && !c.acceptingTasks, idleSince: c == null ? 0 : c.idleStartMilliseconds]
}
println JsonOutput.toJson([queued: queued, nodes: nodes])
"""

CREATE_SCRIPT = r"""
import jenkins.model.Jenkins
import hudson.model.Node
import hudson.slaves.*
import groovy.json.JsonOutput
def launcher = new JNLPLauncher()
launcher.webSocket = true
def node = new DumbSlave(NAME, 'C:\\jenkins', launcher)
node.nodeDescription = 'Temporary Windows VM, deleted after one build'
node.numExecutors = 1
node.labelString = LABEL
node.mode = Node.Mode.EXCLUSIVE
node.retentionStrategy = new RetentionStrategy.Always()
Jenkins.get().addNode(node)
println JsonOutput.toJson([secret: Jenkins.get().getComputer(NAME).jnlpMac])
"""

DELETE_SCRIPT = r"""
import jenkins.model.Jenkins
def n = Jenkins.get().getNode(NAME)
if (n != null) { Jenkins.get().removeNode(n) }
println '{}'
"""


class Jenkins:
    def __init__(self):
        self.opener = urllib.request.build_opener(
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
        self.auth = None
        self.crumb = None

    def _login(self):
        password = subprocess.run(["sh", "-c", JENKINS_PASSWORD_COMMAND], check=True,
                                  capture_output=True, text=True).stdout.strip()
        token = base64.b64encode(f"{JENKINS_USER}:{password}".encode()).decode()
        self.auth = "Basic " + token
        crumb = json.loads(self._request("crumbIssuer/api/json"))
        self.crumb = (crumb["crumbRequestField"], crumb["crumb"])

    def _request(self, path, data=None):
        request = urllib.request.Request(JENKINS_URL + path, data=data)
        request.add_header("Authorization", self.auth)
        if data is not None:
            request.add_header(*self.crumb)
        with self.opener.open(request, timeout=30) as response:
            return response.read().decode()

    def queue_length(self):
        """Builds waiting in Jenkins, for any label: a cheap REST call."""
        for attempt in (1, 2):
            try:
                if self.auth is None:
                    self._login()
                return len(json.loads(self._request("queue/api/json?tree=items[id]"))["items"])
            except urllib.error.HTTPError as e:
                if e.code in (401, 403) and attempt == 1:
                    self.auth = None
                    continue
                raise

    def run(self, script, **variables):
        header = "".join(f"def {k} = {groovy_str(v)}\n" for k, v in variables.items())
        data = urllib.parse.urlencode({"script": header + script}).encode()
        for attempt in (1, 2):
            try:
                if self.auth is None:
                    self._login()
                output = self._request("scriptText", data)
                break
            except urllib.error.HTTPError as e:
                if e.code in (401, 403) and attempt == 1:
                    self.auth = None
                    continue
                raise
        try:
            return json.loads(output.strip().splitlines()[-1])
        except (ValueError, IndexError):
            raise RuntimeError(f"Jenkins script failed:\n{output.strip()}") from None

    def status(self):
        return self.run(STATUS_SCRIPT, LABEL=LABEL, PREFIX=PREFIX)

    def create_node(self, name):
        return self.run(CREATE_SCRIPT, NAME=name, LABEL=LABEL)["secret"]

    def delete_node(self, name):
        self.run(DELETE_SCRIPT, NAME=name)


# ---- VMs -------------------------------------------------------------------------------

def virsh(*args, check=True):
    return subprocess.run(["virsh", "-c", LIBVIRT, "-q", *args], check=check,
                          capture_output=True, text=True)


def list_vms():
    """Our VMs, as {name: state}."""
    names = virsh("list", "--all", "--name").stdout.split()
    return {n: virsh("domstate", n, check=False).stdout.strip()
            for n in names if n.startswith(PREFIX + "-")}


def oem_strings(name, secret):
    """The VM's settings as SMBIOS OEM strings, which Windows cuts to 64 characters: so
    each value goes in pieces, jenkins.KEY.N=PART, that agent-boot.ps1 joins."""
    values = {"url": AGENT_JENKINS_URL, "name": name, "secret": secret, "hosts": AGENT_HOSTS}
    strings = []
    for key, value in values.items():
        size = 64 - len(f"jenkins.{key}.99=")
        for n, start in enumerate(range(0, max(len(value), 1), size)):
            strings.append(f"jenkins.{key}.{n}={value[start:start + size]}")
    return strings


def start_vm(name, secret):
    disk = CLONE_DIR / f"{name}.qcow2"
    subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", "-F", "qcow2",
                    "-b", str(BASE_IMAGE), str(disk)], check=True)
    sysinfo = ",".join(f"oemStrings.entry{i}={v.replace(',', ',,')}"
                       for i, v in enumerate(oem_strings(name, secret)))
    subprocess.run([
        "virt-install", "--connect", LIBVIRT, "--name", name, "--osinfo", "win11",
        "--memory", str(VM_MEMORY_MB), "--vcpus", str(VM_VCPUS), "--cpu", "host-passthrough",
        "--boot", "firmware=efi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes,"
                  "firmware.feature1.name=enrolled-keys,firmware.feature1.enabled=yes",
        "--tpm", "emulator",
        "--disk", f"path={disk},format=qcow2,bus=sata",
        "--network", f"network={NETWORK},model=e1000e",
        "--sysinfo", sysinfo,
        "--graphics", "spice", "--import", "--noautoconsole",
    ], check=True, capture_output=True, text=True)


def delete_vm(name):
    virsh("destroy", name, check=False)
    virsh("undefine", name, "--nvram", check=False)   # also removes its TPM state
    (CLONE_DIR / f"{name}.qcow2").unlink(missing_ok=True)


def available_memory_mb():
    with open("/proc/meminfo") as f:
        for line in f:
            if line.startswith("MemAvailable:"):
                return int(line.split()[1]) // 1024
    return 0


# ---- The loop --------------------------------------------------------------------------

class Scaler:
    def __init__(self):
        self.jenkins = Jenkins()
        self.started = {}          # name -> time this process saw it first
        self.last_note = None
        self.last_full_check = 0.0

    def note(self, message):
        """Log a message only when it changes, to keep the journal readable."""
        if message != self.last_note:
            log(message)
            self.last_note = message

    def remove(self, name, reason):
        log(f"{name}: deleting ({reason})")
        delete_vm(name)
        self.jenkins.delete_node(name)
        self.started.pop(name, None)

    def tick(self):
        status = self.jenkins.status()
        nodes = {n["name"]: n for n in status["nodes"]}
        vms = list_vms()
        now = time.time()
        for name in set(nodes) | set(vms):
            self.started.setdefault(name, now)

        # Delete what is finished, stuck or orphaned
        for name in sorted(set(nodes) | set(vms)):
            node, state = nodes.get(name), vms.get(name)
            age = now - self.started[name]
            if node is None:
                self.remove(name, "its Jenkins node is gone")
            elif node["busy"]:
                continue
            elif node["used"]:
                self.remove(name, "build finished")
            elif state is None:
                self.remove(name, "its VM is gone")
            elif state != "running":
                self.remove(name, f"VM is {state}")
            elif not node["online"] and age > BOOT_TIMEOUT:
                self.remove(name, f"did not connect within {BOOT_TIMEOUT}s")
            elif (node["online"] and status["queued"] == 0
                  and now - node["idleSince"] / 1000 > IDLE_TIMEOUT):
                self.remove(name, f"idle for {IDLE_TIMEOUT}s with nothing queued")
            else:
                continue
            nodes.pop(name, None)

        # Disks left behind by a crash
        for disk in CLONE_DIR.glob(f"{PREFIX}-*.qcow2"):
            if disk.stem not in nodes and disk.stem not in vms:
                disk.unlink(missing_ok=True)

        # Start a VM for each waiting build that no new VM will pick up
        waiting_for_build = sum(1 for n in nodes.values() if not n["used"] and not n["busy"])
        wanted = status["queued"] - waiting_for_build
        if wanted <= 0:
            self.note(f"{len(nodes)} VM(s), nothing waiting")
            return
        if not BASE_IMAGE.exists():
            self.note(f"{wanted} build(s) waiting, but there is no base image at {BASE_IMAGE}")
            return
        # VMs started in the last few minutes have not taken all their memory yet
        recent = sum(1 for n in nodes if now - self.started.get(n, now) < 300)
        by_memory = (available_memory_mb() - RESERVE_MEMORY_MB - recent * VM_MEMORY_MB) // VM_MEMORY_MB
        room = max(0, min(MAX_VMS - len(nodes), by_memory))
        if room == 0:
            self.note(f"{wanted} build(s) waiting; no room for another VM "
                      f"({len(nodes)} of {MAX_VMS} running, {available_memory_mb()} MB free)")
            return
        for _ in range(min(wanted, room)):
            name = f"{PREFIX}-{secrets.token_hex(3)}"
            log(f"{name}: starting for a waiting build")
            secret = self.jenkins.create_node(name)
            self.started[name] = time.time()
            try:
                start_vm(name, secret)
            except subprocess.CalledProcessError as e:
                log(f"{name}: could not start the VM: {(e.stderr or '').strip()}")
                self.remove(name, "VM failed to start")
        self.last_note = None

    def loop(self):
        CLONE_DIR.mkdir(parents=True, exist_ok=True)
        log(f"Watching {JENKINS_URL} for builds labelled '{LABEL}' "
            f"(up to {MAX_VMS} VMs of {VM_VCPUS} CPUs and {VM_MEMORY_MB} MB)")
        while True:
            busy = True
            try:
                # Skip the full check while nothing is queued and no VM exists
                busy = (bool(self.started) or self.jenkins.queue_length() > 0
                        or time.time() - self.last_full_check >= FULL_CHECK_SECONDS)
                if busy:
                    self.last_full_check = time.time()
                    self.tick()
            except Exception as e:          # keep going; Jenkins may be restarting
                self.note(f"Error: {e}")
            time.sleep(POLL_SECONDS if busy else IDLE_POLL_SECONDS)


def main():
    command = sys.argv[1] if len(sys.argv) > 1 else "run"
    if command == "run":
        Scaler().loop()
    elif command == "status":
        print(json.dumps({"jenkins": Jenkins().status(), "vms": list_vms(),
                          "base_image": BASE_IMAGE.exists(),
                          "free_memory_mb": available_memory_mb()}, indent=2))
    elif command == "check":
        jenkins, name = Jenkins(), f"{PREFIX}-check"
        secret = jenkins.create_node(name)
        print(f"created node {name}; secret is {len(secret)} characters")
        print(json.dumps(jenkins.status(), indent=2))
        jenkins.delete_node(name)
        print(f"deleted node {name}")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
