"""Exercise project trace role selection with a fake gcloud and no cloud access."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "platforms/google-cloud/setup.sh"
ROLE = "projects/my-project/roles/TraceRead"
GET = "cloudtrace.traces.get"


class TraceRole(unittest.TestCase):
    def invoke(self, *options, permissions=(GET,), name=ROLE, stage="GA"):
        with tempfile.TemporaryDirectory() as work:
            cli = Path(work) / "gcloud"
            cli.write_text("""#!/bin/bash
case "$*" in
  "iam roles describe TraceRead --project=my-project --format=json") printf '%s' "$ROLE_DEFINITION" ;;
  *describe*|*list*) exit 1 ;;
  *) touch "$HOME/unexpected"; exit 2 ;;
esac
""")
            cli.chmod(0o700)
            result = subprocess.run(
                [
                    "/bin/bash",
                    SCRIPT,
                    "--dry-run",
                    "--non-interactive",
                    "--skip-gemini",
                    "--telemetry-bucket=example-bucket",
                    "--project-id=my-project",
                    "--allow-sa-key",
                    *options,
                ],
                cwd=work,
                env={
                    "PATH": work + os.pathsep + os.environ["PATH"],
                    "HOME": work,
                    "ROLE_DEFINITION": json.dumps(
                        dict(name=name, stage=stage, includedPermissions=permissions)
                    ),
                },
                text=True,
                capture_output=True,
                timeout=10,
            )
            self.assertFalse((Path(work) / "unexpected").exists())
            return result

    def test_opt_in(self):
        for grants in [(GET,), (GET, "cloudtrace.traces.list")]:
            result = self.invoke("--trace-role-id=TraceRead", permissions=grants)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("--role=" + ROLE, result.stdout)
            self.assertNotIn("--role=roles/cloudtrace.user", result.stdout)
            self.assertIn("--role=roles/aiplatform.viewer", result.stdout)

    def test_default(self):
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--role=roles/cloudtrace.user", result.stdout)

    def test_reject_before_setup(self):
        for kwargs in [
            dict(permissions=[]),
            dict(stage="DISABLED"),
            dict(name="another"),
            dict(permissions=[GET, "cloudtrace.tasks.delete"]),
        ]:
            result = self.invoke("--trace-role-id=TraceRead", **kwargs)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("DRY-RUN:", result.stdout)
        for value in ["", "roles/cloudtrace.user", "Missing"]:
            self.assertNotEqual(self.invoke("--trace-role-id=" + value).returncode, 0)


if __name__ == "__main__":
    unittest.main()
