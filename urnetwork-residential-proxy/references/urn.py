#!/usr/bin/env python3
"""URnetwork helper: draw/test/delete proxies using stored API key. Never prints the key."""
import json, os, sys, urllib.request, pathlib, time

KEY_FILE = pathlib.Path(os.environ.get('URNETWORK_KEY_FILE') or (pathlib.Path.home() / '.config/urnetwork/api_key'))
KEY = KEY_FILE.read_text().strip()
API = 'https://api.bringyour.com'
JP = '018bab1d-602c-3952-cc71-7573a687fe34'

def post(path, body, auth=True):
    req = urllib.request.Request(API+path, data=json.dumps(body).encode(),
        headers={'Content-Type':'application/json', **({'Authorization':'Bearer '+KEY} if auth else {})})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)

def draw(location_id=None, client_id=None):
    loc = {"client_id": client_id} if client_id else {"location_id": location_id or JP}
    return post('/network/auth-client', {"proxy_config": {"initial_device_state": {"location": {"connect_location_id": loc}}}})

def remove(client_id):
    return post('/network/remove-client', {"client_id": client_id})

def find_providers(location_id=None, count=200, exclude=None):
    body = {"specs": [{"location_id": location_id or JP}], "count": count}
    if exclude: body["exclude_client_ids"] = exclude
    return post('/network/find-providers2', body)

def summarize_client(d):
    # extract client_id, proxy urls from varied shapes
    out = {}
    def walk(o, path=''):
        if isinstance(o, dict):
            for k,v in o.items():
                if k in ('client_id','http_proxy_url','https_proxy_url','proxy_host','http_proxy_port','auth_token') and isinstance(v,(str,int)):
                    out.setdefault(k, v)
                walk(v, path+'/'+k)
        elif isinstance(o, list):
            for v in o: walk(v, path)
    walk(d)
    return out

if __name__ == '__main__':
    cmd = sys.argv[1]
    if cmd == 'draw':
        n = int(sys.argv[2]) if len(sys.argv)>2 else 1
        for i in range(n):
            d = draw()
            print(json.dumps(summarize_client(d)))
            if d.get('error'): print('ERROR:', d['error'])
            time.sleep(1)
    elif cmd == 'providers':
        d = find_providers()
        print(json.dumps(d)[:6000])
    elif cmd == 'remove':
        print(json.dumps(remove(sys.argv[2]))[:500])
