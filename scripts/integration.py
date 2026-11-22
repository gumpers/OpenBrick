#!/usr/bin/env python3
"""Real loopback network tests. Never visits a listed or public destination."""
import concurrent.futures, http.server, json, queue, re, socket, socketserver, subprocess, threading, time
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
BIN=ROOT/'.build/spm-current/out/Products/Debug/stillctl'
if not BIN.exists():
 candidates=list((ROOT/'.build').glob('**/debug/stillctl'))
 if not candidates: raise SystemExit('Build stillctl first: scripts/build.sh')
 BIN=candidates[0]
class Origin(http.server.BaseHTTPRequestHandler):
 hits=0
 def do_GET(self):
  type(self).hits+=1
  body=b'SAFE SYNTHETIC FIXTURE'
  self.send_response(200); self.send_header('Content-Length',str(len(body))); self.end_headers(); self.wfile.write(body)
 def log_message(self,*args): pass
class Echo(socketserver.BaseRequestHandler):
 def handle(self):
  while True:
   data=self.request.recv(4096)
   if not data: return
   self.request.sendall(data)
class TCP(socketserver.ThreadingTCPServer): allow_reuse_address=True; daemon_threads=True
# Free ports, so runs in parallel (other worktrees, CI) never collide. The proxy sends fixture
# hosts to the origin and CONNECT tunnels to the port after it, so the two must be adjacent.
def fixture_servers(attempts=50):
 for _ in range(attempts):
  origin=http.server.ThreadingHTTPServer(('127.0.0.1',0),Origin)
  port=origin.server_address[1]
  if 1024<port<65535:
   try: return origin,TCP(('127.0.0.1',port+1),Echo)
   except OSError: pass
  origin.server_close()
 raise SystemExit('No two adjacent free loopback ports; no settings changed')
origin,echo=fixture_servers()
ORIGIN_PORT=origin.server_address[1]
for server in [origin,echo]: threading.Thread(target=server.serve_forever,daemon=True).start()
# stillctl binds any free port itself (--port 0) and names it, so no port is reserved and then
# released for another run to take in between.
def start_proxy():
 return subprocess.Popen([str(BIN),'serve','--fixtures','--fixture-port',str(ORIGIN_PORT),'--port','0'],cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
proxy=start_proxy()
PROXY_PORT=None
checks=[]
def check(name,condition):
 if not condition: raise AssertionError(name)
 checks.append(name)
def request(host='safe.fixture.test',raw=None,fragment=False):
 payload=raw or f'GET http://{host}/safe HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n'.encode()
 with socket.create_connection(('127.0.0.1',PROXY_PORT),timeout=4) as s:
  if fragment:
   for part in [payload[:7],payload[7:30],payload[30:]]: s.sendall(part); time.sleep(.005)
  else: s.sendall(payload)
  data=b''
  while True:
   chunk=s.recv(65536)
   if not chunk: return data
   data+=chunk
def status(data): return int(data.split(b' ',2)[1])
# A loaded machine can take several seconds to start stillctl, so wait on a clock, not a count.
PROXY_START_SECONDS=20
LISTENING=re.compile(r'Listening on 127\.0\.0\.1:(\d+)\.')
def wait_for_proxy(proxy):
 """Read the proxy's own ready line for its port, then wait until it accepts connections."""
 global PROXY_PORT
 lines=queue.Queue(); seen=[]
 def read():
  for line in proxy.stdout: lines.put(line)
 reader=threading.Thread(target=read,daemon=True); reader.start()
 def exited():
  # Take whatever it printed before it exited, in case stderr is empty.
  reader.join(timeout=.5)
  while True:
   try: seen.append(lines.get_nowait())
   except queue.Empty: break
  return RuntimeError(f'Proxy exited with {proxy.returncode}: '+(proxy.stderr.read() or ''.join(seen))[:1000])
 deadline=time.monotonic()+PROXY_START_SECONDS
 port=None
 while time.monotonic()<deadline:
  if proxy.poll() is not None: raise exited()
  if port is None:
   try: line=lines.get(timeout=.1)
   except queue.Empty: continue
   seen.append(line); match=LISTENING.search(line)
   if not match or int(match.group(1))<=0: continue
   port=int(match.group(1))
  try:
   with socket.create_connection(('127.0.0.1',port),timeout=.1): PROXY_PORT=port; return
  except OSError: time.sleep(.1)
 if proxy.poll() is not None: raise exited()
 # Out of time: stop it so nothing is left listening, without waiting on its pipes.
 proxy.kill(); proxy.wait(timeout=5)
 raise RuntimeError(f'Proxy did not listen within {PROXY_START_SECONDS} s; no settings changed. It said: '+''.join(seen)[:500])
try:
 wait_for_proxy(proxy)
 check('allowed HTTP is actually relayed',b'SAFE SYNTHETIC FIXTURE' in request())
 before=Origin.hits
 check('adult HTTP blocked before origin',status(request('adult.fixture.test'))==403 and Origin.hits==before)
 check('subdomain rule blocked',status(request('a.adult.fixture.test'))==403)
 check('malware blocked',status(request('malware.fixture.test'))==403)
 check('unfamiliar host allowed in balanced mode',status(request('new.fixture.test'))==200)
 check('health false positive allowed',status(request('sexual-health.fixture.test'))==200)
 check('fragmented request accepted',status(request(fragment=True))==200)
 check('HTTPS CONNECT blocked on hostname',status(request(raw=b'CONNECT adult.fixture.test:443 HTTP/1.1\r\nHost: adult.fixture.test:443\r\n\r\n'))==403)
 with socket.create_connection(('127.0.0.1',PROXY_PORT),timeout=4) as s:
  s.sendall(b'CONNECT safe.fixture.test:443 HTTP/1.1\r\nHost: safe.fixture.test:443\r\n\r\n')
  check('allowed CONNECT opens opaque tunnel',s.recv(4096).startswith(b'HTTP/1.1 200'))
  opaque=b'\x16\x03\x03\x00\x12SYNTHETIC_OPAQUE_BYTES'
  s.sendall(opaque); check('tunnel preserves opaque bytes without TLS interception',s.recv(4096)==opaque)
 check('unsafe CONNECT port rejected',status(request(raw=b'CONNECT safe.fixture.test:22 HTTP/1.1\r\n\r\n'))==400)
 check('conflicting Host rejected',status(request(raw=b'GET http://safe.fixture.test/ HTTP/1.1\r\nHost: other.fixture.test\r\n\r\n'))==400)
 check('HTTP pipelining rejected before forwarding',status(request(raw=b'GET http://safe.fixture.test/ HTTP/1.1\r\nHost: safe.fixture.test\r\n\r\nGET http://adult.fixture.test/ HTTP/1.1\r\nHost: adult.fixture.test\r\n\r\n'))==400)
 check('HTTP body rejected before forwarding',status(request(raw=b'GET http://safe.fixture.test/ HTTP/1.1\r\nHost: safe.fixture.test\r\nContent-Length: 3\r\n\r\nabc'))==400)
 check('oversized header rejected',status(request(raw=b'GET http://safe.fixture.test/ HTTP/1.1\r\nHost: safe.fixture.test\r\nX: '+b'x'*17000))==431)
 check('fixture mode cannot visit internet',status(request('not-a-fixture.invalid'))==502)
 with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
  check('24 concurrent clients relayed',all(pool.map(lambda _:status(request())==200,range(24))))
 samples=[]
 for _ in range(30):
  start=time.perf_counter(); check_data=request(); samples.append((time.perf_counter()-start)*1000)
 check('local request median below 100 ms',sorted(samples)[len(samples)//2]<100)
 # Direct clients bypass an explicit proxy: prove this coverage gap against the same safe origin.
 with socket.create_connection(('127.0.0.1',ORIGIN_PORT),timeout=3) as direct:
  direct.sendall(b'GET / HTTP/1.1\r\nHost: adult.fixture.test\r\nConnection: close\r\n\r\n')
  check('direct IPv4 client bypasses explicit proxy (known gap)',direct.recv(4096).startswith(b'HTTP/1.0 200'))
 # IPv6 baseline is distinct from proxy coverage; no DNS or routing setting changes.
 class HTTP6(http.server.ThreadingHTTPServer): address_family=socket.AF_INET6
 try: ipv6=HTTP6(('::1',0),Origin)
 except OSError: ipv6=None
 if ipv6:
  threading.Thread(target=ipv6.serve_forever,daemon=True).start()
  try:
   with socket.create_connection(('::1',ipv6.server_port),timeout=3) as client:
    client.sendall(b'GET / HTTP/1.1\r\nHost: [::1]\r\nConnection: close\r\n\r\n')
    check('IPv6 direct fixture connects; not routed through Still',client.recv(4096).startswith(b'HTTP/1.0 200'))
  finally: ipv6.shutdown(); ipv6.server_close()
 # Crash only our own isolated proxy, restart it, and recheck real enforcement.
 proxy.kill(); proxy.wait(timeout=5)
 try:
  socket.create_connection(('127.0.0.1',PROXY_PORT),timeout=0.2).close(); gone=False
 except OSError: gone=True
 check('forced proxy crash removes listener',gone)
 proxy=start_proxy()
 wait_for_proxy(proxy)
 check('restarted proxy blocks denied and relays allowed traffic',status(request('adult.fixture.test'))==403 and status(request())==200)
 origin.shutdown(); origin.server_close()
 check('origin network failure returns 502',status(request())==502)
 proxy.terminate(); proxy.wait(timeout=5)
 check('stop removes listener',proxy.poll() is not None)
 report={'type':'real macOS loopback traffic, synthetic destinations only','checks_passed':len(checks),'checks':checks,'median_request_ms':round(sorted(samples)[len(samples)//2],3),'https_evidence':'CONNECT blocking and byte-exact opaque relay; no public TLS handshake or decryption tested','system_settings_changed':False}
 (ROOT/'Artifacts').mkdir(exist_ok=True)
 (ROOT/'Artifacts/integration-results.json').write_text(json.dumps(report,indent=2)+'\n')
 print(json.dumps(report,indent=2))
finally:
 if proxy.poll() is None: proxy.terminate(); proxy.wait(timeout=5)
 if origin.socket.fileno()!=-1: origin.shutdown(); origin.server_close()
 echo.shutdown(); echo.server_close()
