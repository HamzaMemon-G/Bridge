"""Offline comparison of the selectable engine and fixed-layout builds.
Run from the source directory with stable rustc and clang on PATH.
"""
import pathlib,subprocess,shutil,tempfile,statistics
root=pathlib.Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as tmp:
 d=pathlib.Path(tmp)
 for f in (root/'Sources/Engine').glob('*.rs'):shutil.copy(f,d)
 shutil.copy(root/'Sources/CoreAudio/mixer.h',d)
 source=(root/'Sources/Engine/engine.rs').read_text()
 start=source.index('    match layout::current()')
 end=source.index('\n}',start)
 harness=(root/'Tests/Bench.c').read_text().replace('int main(){','int main(int argc,char**argv){').replace('int m=0;m<3','int m=atoi(argv[1]);m<=atoi(argv[1])').replace('load<6','load<1').replace('%.2f','%.4f')
 (d/'Bench.c').write_text(harness)
 for tag in ['all',0,1,2]:
  code=source if tag=='all' else source[:start]+f'    mix_for::<{tag},{[2,5,8][tag]}>(state,playback);'+source[end:]
  (d/'engine.rs').write_text(code)
  subprocess.run(['rustc','--edition=2021','--crate-name','bridge_engine','--crate-type','staticlib','-Copt-level=3','-Clto','-Ccodegen-units=1','-Cpanic=abort','-Awarnings','engine.rs'],cwd=d,check=True)
  subprocess.run(['clang','-O3','Bench.c','libbridge_engine.a','-framework','Security','-framework','CoreFoundation','-o',str(tag)],cwd=d,check=True)
 for m in range(3):
  vals={m:[], 'all':[]}
  for j in range(10):
   for tag in ([m,'all'] if j%2==0 else ['all',m]):
    row=subprocess.check_output([str(d/str(tag)),str(m)],cwd=d,text=True)
    vals[tag].append(float(row.split('median ')[1].split()[0]))
  a,b=[statistics.median(x) for x in vals.values()]
  print(['Standard','Banana','Potato'][m], 'fixed',round(a,2),'selectable',round(b,2),'delta %',round(100*(b/a-1),2),flush=True)
  print(vals,flush=True)
