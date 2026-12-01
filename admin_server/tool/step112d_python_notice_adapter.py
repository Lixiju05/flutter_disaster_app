"""Local interoperability proposal; does not change the communication team's CLI.
Wire bytes and parent documents are untouched. No network or credential loading.
"""
import copy,re

def replacement_guards(project,uid,writes):
 if project!='hucares-staging' and not project.startswith('demo-'):raise ValueError('TEST_PROJECT_REQUIRED')
 if not uid or '/' in uid or not 0<len(writes)<=4:raise ValueError('BOUNDED_PAIRED_BATCH_REQUIRED')
 out=copy.deepcopy(writes); prefix=f'projects/{project}/databases/(default)/documents/'
 wires={};records={};groups={}
 for w in out:
  name=w.get('update',{}).get('name','')
  if not name.startswith(prefix) or w.get('currentDocument')!={'exists':False}:raise ValueError('CREATE_ONLY_REQUIRED')
  path=name[len(prefix):].split('/')
  if len(path)!=2 or not re.fullmatch('[0-9a-f]{16}',path[1]):raise ValueError('NOTICE_PATH_REQUIRED')
  f=w['update']['fields']
  if f.get('createdBy',{}).get('stringValue')!=uid:raise ValueError('ACTOR_MISMATCH')
  if path[0]=='admin_notices':wires[path[1]]=w
  elif path[0]=='admin_notice_records':records[path[1]]=w
  else:raise ValueError('NOTICE_PAIR_REQUIRED')
 if set(wires)!=set(records) or len(records)*2!=len(out):raise ValueError('NOTICE_PAIR_REQUIRED')
 for id,w in records.items():
  f=w['update']['fields']; original=f.get('replaces',{}).get('stringValue')
  if original:
   if not re.fullmatch('[0-9a-f]{16}',original):raise ValueError('ORIGINAL_ID_REJECTED')
   groups.setdefault(original,[]).append((id,f['batchId']['stringValue']))
 for original,children in groups.items():
  batches={b for _,b in children}
  if len(batches)!=1:raise ValueError('REPLACEMENT_BATCH_MISMATCH')
  out.append({'update':{'name':prefix+f'admin_notice_records/{original}/replacements/current','fields':{'schemaVersion':{'integerValue':'1'},'replacementIds':{'arrayValue':{'values':[{'stringValue':id} for id,_ in children]}},'batchId':{'stringValue':children[0][1]},'createdBy':{'stringValue':uid}}},'currentDocument':{'exists':False},'updateTransforms':[{'fieldPath':'createdAt','setToServerValue':'REQUEST_TIME'}]})
 return out
