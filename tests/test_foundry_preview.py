"""Verify Azure grant previews using CLI and PowerShell substitutes."""

from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

FOLDER = Path(__file__).resolve().parents[1] / "platforms/azure-ai-foundry"
ACCOUNT = "/subscriptions/example/resourceGroups/sample/providers/Microsoft.CognitiveServices/accounts/demo"
AZ = r"""#!/bin/sh
case "$*" in
    "account show "*) echo example ;;
    "cognitiveservices account list "*)
        printf '[{"id":"%s","name":"demo","kind":"AIServices"}]\n' "$ACCOUNT" ;;
    "rest --method get "*)
        case "$*" in
            *page2*) [ -z "$FAIL" ] || exit 1
                echo '{"value":[{"name":"demo/beta"}]}' ;;
            *) echo '{"value":[{"name":"demo/alpha"}],"nextLink":"https://management.azure.com/page2"}' ;;
        esac ;;
    *) echo unexpected >> "$MARKER"; exit 1 ;;
esac
"""
PS = r"""
function Get-AzContext { @{ Tenant = @{ Id = 'example' } } }
function Get-AzSubscription { @{ Name = 'sample' } }
function Invoke-AzRestMethod {
    param($Method, $Uri)
    if ($Method -ne 'GET') { throw 'unexpected method' }
    if ($Uri -like '*/page2') {
        if ($env:FAIL) { return @{StatusCode = 403} }
        $body = '{"value":[{"name":"demo/beta"}]}'
    } elseif ($Uri -like '*/projects?*') {
        $body = '{"value":[{"name":"demo/alpha"}],"nextLink":"https://management.azure.com/page2"}'
    } else {
        $body = '{"value":[{"id":"' + $env:ACCOUNT + '","name":"demo","properties":{"endpoints":{"ai":"https://demo.services.ai.azure.com"}}}]}'
    }
    return @{StatusCode = 200; Content = $body}
}
function New-AzRoleAssignment { throw 'unexpected role write' }
function New-AzADAppCredential { throw 'unexpected credential' }
function New-AzADApplication { throw 'unexpected creation' }
function New-AzADServicePrincipal { throw 'unexpected principal' }
"""


class Preview(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.marker = self.home / "unexpected"
        self.env = dict(
            HOME=str(self.home),
            PATH=str(self.home) + os.pathsep + os.environ["PATH"],
            ACCOUNT=ACCOUNT,
            MARKER=str(self.marker),
            POWERSHELL_TELEMETRY_OPTOUT="1",
            PSModulePath=str(self.home),
        )
        for command, stub in (
            ("az", AZ),
            ("curl", '#!/bin/sh\necho unexpected >> "$MARKER"; exit 1\n'),
        ):
            file = self.home / command
            file.write_text(stub)
            file.chmod(0o700)
        for module, src in (("Az.Accounts", PS), ("Az.Resources", "# empty")):
            folder = self.home / module
            folder.mkdir()
            (folder / (module + ".psm1")).write_text(src)

    def execute(self, cmd, *args, fail=False):
        p = subprocess.run(
            [*cmd, *args],
            env={**self.env, "FAIL": "1" if fail else ""},
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=15,
            stdin=subprocess.DEVNULL,
        )
        self.assertFalse(self.marker.exists())
        self.assertNotIn("Paste these values", p.stdout)
        return p

    def verify(self, cmd, conflict, scoped):
        p = self.execute(cmd)
        self.assertEqual(p.returncode, 0, p.stdout)
        self.assertIn("two-year client secret", p.stdout)
        self.assertIn("Reader @ /subscriptions/example", p.stdout)
        self.assertIn("Monitoring Reader @ /subscriptions/example", p.stdout)
        self.assertIn("Foundry User @ /subscriptions/example\n", p.stdout)
        for project in ("alpha", "beta"):
            self.assertIn(
                "Foundry User @ " + ACCOUNT + "/projects/" + project, p.stdout
            )
        self.assertIn("No changes made", p.stdout)
        narrow = self.execute(cmd, scoped)
        self.assertEqual(narrow.returncode, 0, narrow.stdout)
        self.assertNotIn("Foundry User @ /subscriptions/example\n", narrow.stdout)
        self.assertEqual(narrow.stdout.count("Foundry User @ "), 2)
        for project in ("alpha", "beta"):
            self.assertIn(
                "Foundry User @ " + ACCOUNT + "/projects/" + project, narrow.stdout
            )
        self.assertIn("] Reader @ /subscriptions/example\n", narrow.stdout)
        self.assertIn("Monitoring Reader @ /subscriptions/example\n", narrow.stdout)
        self.assertIn("inherited grants remain", narrow.stdout)
        self.assertNotEqual(self.execute(cmd[:-1], conflict, scoped).returncode, 0)
        incomplete = self.execute(cmd, fail=True)
        self.assertEqual(incomplete.returncode, 2, incomplete.stdout)
        self.assertIn("Incomplete preview", incomplete.stdout)
        self.assertNotEqual(self.execute(cmd, conflict).returncode, 0)

    def test_bash(self):
        self.verify(
            [
                "bash",
                str(FOLDER / "setup.sh"),
                "--subscriptions",
                "example",
                "--dry-run",
            ],
            "--verify-only",
            "--foundry-project-grants-only",
        )

    @unittest.skipUnless(shutil.which("pwsh"), "PowerShell 7 required")
    def test_powershell(self):
        self.verify(
            [
                "pwsh",
                "-NoProfile",
                "-NonInteractive",
                "-File",
                str(FOLDER / "setup.ps1"),
                "-SubscriptionIds",
                "example",
                "-DryRun",
            ],
            "-VerifyOnly",
            "-FoundryProjectGrantsOnly",
        )
