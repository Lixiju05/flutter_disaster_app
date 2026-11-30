"""Run in your own PowerShell. Prompts once for the two existing synthetic accounts."""
import os,subprocess,json,sys
from pathlib import Path
root=Path(__file__).resolve().parents[2];project='hucares-staging'
env={**os.environ,'CLOUDSDK_CONFIG':str(Path.home()/'.config/gcloud-hucares-staging')}
gcloud=str(Path(os.environ['LOCALAPPDATA'])/'Google/Cloud SDK/google-cloud-sdk/bin/gcloud.cmd')
def capture(args):
 r=subprocess.run([gcloud,*args,'--quiet'],env=env,capture_output=True,text=True,encoding='utf-8',errors='replace',timeout=45)
 if r.returncode:raise RuntimeError('STAGING_OPERATOR_READ_FAILED_RAW_SUPPRESSED')
 return json.loads(r.stdout)
try:
 manifest=json.loads((root/'admin_server/docs/step112b_approved_manifest.json').read_text(encoding='utf-8-sig'))
 if manifest['project']!=project or manifest['database']!='(default)':raise RuntimeError('MANIFEST_REJECTED')
 keys=capture(['services','api-keys','list','--project='+project,'--format=json'])
 if len(keys)!=1:raise RuntimeError('STAGING_API_KEY_SELECTION_REQUIRED')
 keyid=keys[0]['name'].rsplit('/',1)[-1]
 key=capture(['services','api-keys','get-key-string',keyid,'--project='+project,'--location=global','--format=json']).get('keyString')
 if not key:raise RuntimeError('STAGING_API_KEY_NOT_AVAILABLE')
 env['STAGING_AUTH_API_KEY']=key
 ps=str(Path(os.environ['SystemRoot'])/'System32/WindowsPowerShell/v1.0/powershell.exe')
 result=subprocess.run([ps,'-NoProfile','-File',str(root/'admin_server/tool/step112b_auth.ps1')],cwd=root,env=env)
 sys.exit(result.returncode)
except Exception as e:
 print(str(e) if isinstance(e,RuntimeError) else 'STEP112B_AUTH_LAUNCH_FAILED_RAW_SUPPRESSED');sys.exit(1)
