#!/usr/bin/env python3
import datetime as dt,importlib.util,unittest,plistlib
from unittest.mock import patch
from pathlib import Path
spec=importlib.util.spec_from_file_location('preflight',Path(__file__).with_name('signing-preflight.py'));m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
class Gates(unittest.TestCase):
 def setUp(self):
  self.now=dt.datetime(2026,10,23,tzinfo=dt.timezone.utc);self.ent={m.CAP:['content-filter-provider-systemextension'],m.GROUP:['TEAM123456.app.still.shared'],m.NFC:['NDEF'],'com.apple.developer.family-controls':True,'com.apple.developer.system-extension.install':True}
  self.profile={'TeamIdentifier':['TEAM123456'],'ExpirationDate':self.now+dt.timedelta(days=2),'Entitlements':{'application-identifier':'TEAM123456.dev.fixture.still',**self.ent}}
 def check(self):return m.profile_gates(self.profile,self.ent,'dev.fixture.still','TEAM123456',self.now)
 def test_valid_existing_profile(self):self.assertEqual(self.check(),[])
 def test_expired(self):self.profile['ExpirationDate']=self.now;self.assertTrue(any('expired' in i for i in self.check()))
 def test_wrong_team(self):self.profile['TeamIdentifier']=['OTHER12345'];self.assertTrue(any('team' in i for i in self.check()))
 def test_wrong_app(self):self.profile['Entitlements']['application-identifier']='TEAM123456.other.app';self.assertTrue(any('identifier' in i for i in self.check()))
 def test_missing_capability(self):self.profile['Entitlements'][m.CAP]=[];self.assertTrue(any('Network' in i for i in self.check()))
 def test_missing_group(self):self.profile['Entitlements'][m.GROUP]=[];self.assertTrue(any('App Group' in i for i in self.check()))
 def test_missing_nfc_capability(self):self.profile['Entitlements'][m.NFC]=[];self.assertTrue(any('NFC Tag Reading' in i for i in self.check()))
 def test_missing_family_controls(self):self.profile['Entitlements']['com.apple.developer.family-controls']=False;self.assertTrue(any('Family Controls' in i for i in self.check()))
 def test_missing_install_permission(self):self.profile['Entitlements']['com.apple.developer.system-extension.install']=False;self.assertTrue(any('installation' in i for i in self.check()))
 def test_ad_hoc_is_never_a_real_team_signature(self):
  outputs=[(0,b'',b''),(0,b'',b'Signature=adhoc\nTeamIdentifier=not set\n'),(0,plistlib.dumps(self.ent),b'')]
  with patch.object(m,'run',side_effect=outputs):
   issues,facts,_=m.inspect_signature(Path('/private/tmp/still-no-such-test-app.app'),'dev.fixture.still',['content-filter-provider-systemextension'],'TEAM123456.app.still.shared')
  self.assertFalse(facts['team_present']);self.assertTrue(any('real Apple team' in i for i in issues))
 def test_wildcard_profile_app_matching(self):self.profile['Entitlements']['application-identifier']='TEAM123456.dev.fixture.*';self.assertEqual(self.check(),[])
if __name__=='__main__':unittest.main()
