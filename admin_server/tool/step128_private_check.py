"""User-run, memory-only check. Never accepts an operation target or writes data.
No Chrome/ADC/DPAPI/private-key access. No password/token arguments or files.
"""
import base64
import getpass
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

PROJECT = "bitchat-android-disaster-app"
SERVICE = "hucares-admin-production-business"
REVISION = SERVICE + "-00001-btq"
API = "https://hucares-admin-production-business-zrpz33lsma-de.a.run.app/api"
PUBLIC = "https://hucares-admin.web.app/api"
GATE = "https://firestore.googleapis.com/v1/projects/" + PROJECT + "/databases/(default)/documents/admin_deployment_policies/production-writer"

class CheckError(Exception):
    pass

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise CheckError("REDIRECT_REJECTED")


def request(url, body=None, headers=None):
    if url not in (API, PUBLIC, GATE):
        raise CheckError("RESOURCE_SCOPE_REJECTED")
    q = urllib.request.Request(url, headers={"Content-Type": "application/json", **(headers or {})}, data=None if body is None else json.dumps(body).encode())
    try:
        with urllib.request.build_opener(NoRedirect()).open(q, timeout=40) as response:
            return response.status, json.load(response)
    except urllib.error.HTTPError as error:
        # Never print response bodies, requests, email, password or tokens.
        try:
            code = json.load(error).get("code", "UPSTREAM_REJECTED")
        except (ValueError, AttributeError):
            code = "UPSTREAM_REJECTED"
        if not isinstance(code, str) or not re.fullmatch(r"[A-Z][A-Z0-9_]{0,80}", code):
            code = "UPSTREAM_REJECTED"
        return error.code, {"code": code}


def cli(args):
    executable = Path(os.environ["LOCALAPPDATA"]) / "Google/Cloud SDK/google-cloud-sdk/bin/gcloud.cmd"
    env = {**os.environ, "CLOUDSDK_CONFIG": str(Path.home() / ".config/gcloud-hucares-staging"), "CLOUDSDK_CORE_DISABLE_PROMPTS": "1"}
    r = subprocess.run([str(executable), *args, "--project=" + PROJECT, "--quiet"], env=env, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=70)
    if r.returncode:
        raise CheckError("GCLOUD_READ_OR_AUTH_FAILED")
    return r.stdout.strip()


def validate_id_token(raw, uid):
    try:
        payload = raw.split(".")[1]
        c = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        assert c["aud"] == PROJECT and c["iss"] == "https://securetoken.google.com/" + PROJECT
        assert c["sub"] == uid and uid and c["exp"] > time.time() + 60
    except Exception:
        raise CheckError("FIREBASE_TOKEN_SCOPE_REJECTED") from None
    # Signature/account/admin verification is performed by the backend, not JWT decoding.


def preflight():
    if cli(["config", "get-value", "auth/impersonate_service_account"]) not in ("", "(unset)"):
        raise CheckError("UNEXPECTED_GLOBAL_IMPERSONATION")
    s = json.loads(cli(["run", "services", "describe", SERVICE, "--region=asia-east1", "--format=json"]))
    e = {x["name"]: x.get("value") for x in s["spec"]["template"]["spec"]["containers"][0]["env"]}
    if s["status"]["latestReadyRevisionName"] != REVISION or e.get("FIREBASE_PROJECT_ID") != PROJECT or e.get("FIREBASE_DATABASE_ID") != "(default)" or e.get("FIREBASE_ADMIN_ROLE_COLLECTION") != "admins" or e.get("DEPLOYMENT_PRODUCTION_NOTICE_ENABLED") != "false":
        raise CheckError("CANDIDATE_CONFIGURATION_CHANGED")
    runtime = "hucares-prod-business-runtime@" + PROJECT + ".iam.gserviceaccount.com"
    writer = "hucares-production-writer@" + PROJECT + ".iam.gserviceaccount.com"
    if s["spec"]["template"]["spec"].get("serviceAccountName") != runtime or e.get("FIRESTORE_RUNTIME_SERVICE_ACCOUNT") != runtime or e.get("FIRESTORE_WRITER_SERVICE_ACCOUNT") != writer:
        raise CheckError("CANDIDATE_IDENTITY_CHANGED")
    if any(t.get("percent", 0) and t.get("revisionName") != REVISION for t in s["status"].get("traffic", [])):
        raise CheckError("CANDIDATE_TRAFFIC_CHANGED")
    policy = json.loads(cli(["run", "services", "get-iam-policy", SERVICE, "--region=asia-east1", "--format=json"]))
    if any(m in ("allUsers", "allAuthenticatedUsers") for b in policy.get("bindings", []) for m in b.get("members", [])):
        raise CheckError("PRIVATE_CANDIDATE_REQUIRED")
    access = cli(["auth", "print-access-token"])
    status, gate = request(GATE, headers={"Authorization": "Bearer " + access})
    access = None
    if status != 200 or gate.get("fields", {}).get("enabled") != {"booleanValue": False}:
        raise CheckError("GATE_FALSE_REQUIRED")
    return cli(["auth", "print-identity-token"])


def verify(iam, email, password):
    headers = {"X-Serverless-Authorization": "Bearer " + iam}
    status, response = request(API, {"type": "cloudAuth", "operation": "signInWithPassword", "data": {"email": email, "password": password, "returnSecureToken": True}}, headers)
    password = None
    if status != 200:
        raise CheckError("ADMIN_LOGIN_REJECTED_" + str(status))
    auth = response["data"]
    validate_id_token(auth["idToken"], auth["localId"])
    headers["Authorization"] = "Bearer " + auth["idToken"]
    public_headers = {"Authorization": headers["Authorization"]}
    auth = response = None
    try:
        query = {"type": "getReadonlySosReports", "limit": 3}
        status, private = request(API, query, headers)
        public_status, public = request(PUBLIC, query, public_headers)
        if status != 200 or public_status != 200:
            raise CheckError("AUTHENTICATED_READ_REJECTED")
        def source(data):
            return sorted(json.dumps({k: e.get(k) for k in ("reportDocumentId", "reportId", "reporterUid", "resident", "sourceCollection")}, sort_keys=True) for e in data["data"]["events"])
        parity = source(private) == source(public)
        count = len(private["data"]["events"])
        # No uid/itemId/clientRequestId: even if the gate changed concurrently,
        # operation validation cannot create a write. Expect the gate rejection.
        denied = 0
        for operation in ("startHealthReportProcessing", "startMeshReportProcessing", "issueInventory", "confirmSupplyPledgeReceipt"):
            status, data = request(API, {"type": operation}, headers)
            if status != 403 or data.get("code") != "PRODUCTION_WRITE_REVOKED":
                raise CheckError("GATE_DENIAL_NOT_PROVEN")
            denied += 1
        status, notice = request(API, {"type": "getProductionNoticeCapability"}, headers)
        if status != 200 or notice.get("data", {}).get("enabled") is not False:
            raise CheckError("NOTICE_DISABLED_NOT_PROVEN")
        return {"status": "STEP128_PRIVATE_ADMIN_CHECK_PASSED" if parity else "STEP128_SOURCE_WINDOW_DIFFERENCE", "project": PROJECT, "authenticatedRead": True, "sourceParity": parity, "sourceScope": "first_3_current_snapshots", "queryCoverage": "with_data" if count else "no_data", "gateBeforeArgumentValidationDenied": denied, "noticeEnabled": False, "businessDataWrites": 0, "writerImpersonationVerified": False}
    finally:
        headers.clear()
        public_headers.clear()
        auth = response = private = public = None


def main():
    if not sys.stdin.isatty():
        raise CheckError("INTERACTIVE_CONSOLE_REQUIRED")
    iam = preflight()
    email = input("Existing production administrator email (local only): ").strip()
    password = getpass.getpass("Password (hidden, never saved): ")
    try:
        print(json.dumps(verify(iam, email, password)))
    finally:
        iam = email = password = None


if __name__ == "__main__":
    try:
        main()
    except CheckError as error:
        print(json.dumps({"status": "not_completed", "code": str(error)}))
        sys.exit(1)
    except Exception:
        print(json.dumps({"status": "not_completed", "code": "CHECK_FAILED_DETAILS_SUPPRESSED"}))
        sys.exit(1)
