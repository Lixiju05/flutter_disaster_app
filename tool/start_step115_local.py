"""Local STEP115 launcher; does not change Windows execution policy or existing services."""
from pathlib import Path
import argparse,os,re,socket,subprocess,getpass,sys,shutil
root=Path(__file__).resolve().parents[1]
parser=argparse.ArgumentParser();parser.add_argument('mode',choices=['backend','flutter']);parser.add_argument('--weather-key',action='store_true');parser.add_argument('--weather-from-environment',action='store_true');args=parser.parse_args()
if (args.weather_key or args.weather_from_environment) and args.mode!='backend':raise SystemExit('WEATHER_BACKEND_ONLY')
if args.weather_key and args.weather_from_environment:raise SystemExit('WEATHER_INPUT_MODE_CONFLICT')
weather_secret=os.environ.get('CWA_API_KEY') if args.weather_from_environment else None
if args.weather_from_environment and (not weather_secret or not 10<=len(weather_secret)<=256 or any(c.isspace() for c in weather_secret)):raise SystemExit('LOCAL_WEATHER_KEY_REQUIRED')
env=dict(os.environ)
for key in list(env):
 if key.startswith(('FIREBASE_','FIRESTORE_','SOS_','SUPPLY_','STAGING_','LOCAL_','MESH_')) or key in ('GOOGLE_APPLICATION_CREDENTIALS','CWA_API_KEY'):env.pop(key,None)
settings=(root/'tool/start_step91_local.ps1').read_text(encoding='utf-8').split('$settings=@{',1)[1].split('}',1)[0]
env.update(dict(re.findall(r"([A-Z_]+)='([^']*)'",settings)))
env.update(LOCAL_EMULATOR_HTTP_PORT='8089',LOCAL_MESH_HANDLING_ENABLED='true',CI='true',FLUTTER_SUPPRESS_ANALYTICS='true')
if env.get('FIREBASE_PROJECT_ID')!='demo-hucares-sos' or env.get('FIREBASE_DATABASE_ID')!='puli-demo' or env.get('FIRESTORE_EMULATOR_HOST')!='127.0.0.1:9099' or env.get('FIREBASE_AUTH_EMULATOR_HOST')!='127.0.0.1:9098':raise SystemExit('LOCAL_SCOPE_REJECTED')
port=8089 if args.mode=='backend' else 8094
with socket.socket() as sock:
 if sock.connect_ex(('127.0.0.1',port))==0:raise SystemExit('PORT_IN_USE_NO_SERVICE_STOPPED')
flutter_on_path=shutil.which('flutter')
sdk_candidates=[Path(os.environ['FLUTTER_ROOT'])] if os.environ.get('FLUTTER_ROOT') else []
if flutter_on_path:sdk_candidates.append(Path(flutter_on_path).resolve().parent.parent)
sdk_candidates.append(Path.home()/'Flutter/flutter') # Existing local setup remains compatible.
sdk=next((p for p in sdk_candidates if (p/'bin/cache/dart-sdk/bin'/('dart.exe' if os.name=='nt' else 'dart')).is_file()),None)
if sdk is None:raise SystemExit('FLUTTER_SDK_REQUIRED: add flutter to PATH or set FLUTTER_ROOT')
dart=sdk/'bin/cache/dart-sdk/bin'/('dart.exe' if os.name=='nt' else 'dart')
if args.mode=='backend':
 if args.weather_from_environment:
  env['CWA_API_KEY']=weather_secret;env['CWA_WEATHER_ENABLED']='true';weather_secret=None
 if args.weather_key:
  if not sys.stdin.isatty():raise SystemExit('INTERACTIVE_SECURE_INPUT_REQUIRED')
  env['CWA_API_KEY']=getpass.getpass('CWA backend API key (RAM only): ');env['CWA_WEATHER_ENABLED']='true'
 command=[dart,'--suppress-analytics','run',root/'admin_server/bin/firebase_business_emulator_server.dart'];cwd=root/'admin_server'
else:
 command=[dart,'--packages='+str(sdk/'packages/flutter_tools/.dart_tool/package_config.json'),sdk/'bin/cache/flutter_tools.snapshot','run','--no-pub','-d','web-server','--web-hostname','127.0.0.1','--web-port','8094','--dart-define=API_BASE_URL=http://127.0.0.1:8089','--dart-define=ADMIN_FIREBASE_PROJECT=demo-hucares-sos','--dart-define=LOCAL_MESH_HANDLING_ENABLED=true','--dart-define=ADMIN_PRESENTATION=true'];cwd=root
raise SystemExit(subprocess.call([str(x) for x in command],cwd=cwd,env=env))
