import base64
import importlib.util
import json
from pathlib import Path
import time
import unittest
from unittest.mock import patch

spec=importlib.util.spec_from_file_location("private_check",Path(__file__).resolve().parents[1]/"tool/step128_private_check.py")
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)

def synthetic_token(**extra):
    data={"sub":"synthetic-admin","aud":m.PROJECT,"iss":"https://securetoken.google.com/"+m.PROJECT,"exp":time.time()+300,**extra}
    return "synthetic."+base64.urlsafe_b64encode(json.dumps(data).encode()).decode().rstrip("=")+".not-a-signature"

class PrivateCheckTests(unittest.TestCase):
    def test_expected_project_and_expiry(self):
        m.validate_id_token(synthetic_token(),"synthetic-admin")
        for extra in [{"aud":"hucares-staging"},{"iss":"unexpected"},{"exp":0},{"sub":"another"}]:
            with self.assertRaises(m.CheckError):m.validate_id_token(synthetic_token(**extra),"synthetic-admin")
    def test_unknown_network_destination_rejected(self):
        with self.assertRaises(m.CheckError):m.request("https://unapproved.invalid/api",{})
    def test_redirect_rejected(self):
        with self.assertRaises(m.CheckError):m.NoRedirect().redirect_request(None,None,None,None,None,None)
    def test_gate_enabled_stops_before_identity_or_user_input(self):
        env={"FIREBASE_PROJECT_ID":m.PROJECT,"FIREBASE_DATABASE_ID":"(default)","FIREBASE_ADMIN_ROLE_COLLECTION":"admins","DEPLOYMENT_PRODUCTION_NOTICE_ENABLED":"false","FIRESTORE_RUNTIME_SERVICE_ACCOUNT":"hucares-prod-business-runtime@"+m.PROJECT+".iam.gserviceaccount.com","FIRESTORE_WRITER_SERVICE_ACCOUNT":"hucares-production-writer@"+m.PROJECT+".iam.gserviceaccount.com"}
        config={"status":{"latestReadyRevisionName":m.REVISION},"spec":{"template":{"spec":{"serviceAccountName":"hucares-prod-business-runtime@"+m.PROJECT+".iam.gserviceaccount.com","containers":[{"env":[{"name":k,"value":v} for k,v in env.items()]}]}}}}
        calls=[]
        def cli(args):
            calls.append(args)
            if args[0]=="config":return ""
            if "describe" in args:return json.dumps(config)
            if "get-iam-policy" in args:return json.dumps({"bindings":[]})
            return "synthetic-access"
        with patch.object(m,"cli",side_effect=cli),patch.object(m,"request",return_value=(200,{"fields":{"enabled":{"booleanValue":True}}})):
            with self.assertRaisesRegex(m.CheckError,"GATE_FALSE_REQUIRED"):m.preflight()
        self.assertFalse(any("print-identity-token" in c for c in calls))
    def responses(self, mismatch=False, gate_changed=False):
        calls=[]
        def request(url,body=None,headers=None):
            calls.append((url,body))
            if body["type"]=="cloudAuth":return 200,{"data":{"idToken":synthetic_token(),"localId":"synthetic-admin","refreshToken":"synthetic-refresh"}}
            if body["type"]=="getReadonlySosReports":
                return 200,{"data":{"events":[{"sourceCollection":"health_reports","reportDocumentId":"synthetic-resident","reportId":"different" if mismatch and url==m.PUBLIC else "same-report","resident":{"state":"active"}}]}}
            if body["type"]=="getProductionNoticeCapability":return 200,{"data":{"enabled":False}}
            self.assertEqual(set(body),{"type"})
            return 403,{"code":"PRODUCTION_OPERATION_REJECTED" if gate_changed else "PRODUCTION_WRITE_REVOKED"}
        return calls,request
    def test_authenticated_check_never_supplies_mutable_target(self):
        calls,request=self.responses()
        with patch.object(m,"request",side_effect=request):r=m.verify("synthetic-iam","synthetic@invalid.example","synthetic-only")
        self.assertEqual(r["status"],"STEP128_PRIVATE_ADMIN_CHECK_PASSED");self.assertEqual(r["gateBeforeArgumentValidationDenied"],4);self.assertFalse(r["writerImpersonationVerified"])
        self.assertEqual(r["businessDataWrites"],0)
    def test_changed_gate_is_not_a_pass(self):
        calls,request=self.responses(gate_changed=True)
        with patch.object(m,"request",side_effect=request):
            with self.assertRaisesRegex(m.CheckError,"GATE_DENIAL_NOT_PROVEN"):m.verify("synthetic-iam","synthetic@invalid.example","synthetic-only")
    def test_different_read_window_not_false_success(self):
        calls,request=self.responses(mismatch=True)
        with patch.object(m,"request",side_effect=request):r=m.verify("synthetic-iam","synthetic@invalid.example","synthetic-only")
        self.assertEqual(r["status"],"STEP128_SOURCE_WINDOW_DIFFERENCE");self.assertFalse(r["sourceParity"])
    def test_non_admin_login_does_not_continue(self):
        with patch.object(m,"request",return_value=(403,{"code":"FIREBASE_ADMIN_REQUIRED"})) as request:
            with self.assertRaisesRegex(m.CheckError,"ADMIN_LOGIN_REJECTED_403"):m.verify("synthetic-iam","synthetic@invalid.example","synthetic-only")
        self.assertEqual(request.call_count,1)

if __name__=="__main__":unittest.main()
