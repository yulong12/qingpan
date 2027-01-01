"""Generate deterministic local files for the visual instrumentation build."""
from pathlib import Path
import sys,subprocess,zipfile,wave
from PIL import Image,ImageDraw
from reportlab.pdfgen.canvas import Canvas
import imageio_ffmpeg
out=Path(sys.argv[1])
out.mkdir(exist_ok=True,parents=True)
for ext,sky,land in [('jpg','#c8e8ff','#205388'),('png','#fce9b5','#246858')]:
 im=Image.new('RGB',(960,640),sky)
 d=ImageDraw.Draw(im)
 d.ellipse((580,80,740,240),fill='#fff9df')
 d.polygon([(0,450),(300,125),(500,350),(710,180),(960,420),(960,640),(0,640)],fill=land)
 d.rectangle((0,460,960,640),fill='#5f9cb1')
 im.save(out/('sample.'+ext))
pdf=Canvas(str(out/'sample.pdf'))
for i in [1,2]:
 pdf.setFont('Helvetica-Bold',28);pdf.drawString(48,730,'QingPan  /  Report  0'+str(i))
 pdf.setFillColorRGB(.1,.3,.8)
 for n in range(6):pdf.rect(45+80*n,300,60,55*(n+1),fill=1,stroke=0)
 pdf.showPage()
pdf.save()
with zipfile.ZipFile(out/'sample.zip','w') as z:
 z.writestr('Documents/Notes.txt','sample');z.writestr('Photos/Lake.jpg',(out/'sample.jpg').read_bytes())
with wave.open(str(out/'sample.wav'),'wb') as w:
 w.setparams((1,2,8000,0,'NONE',''));w.writeframes(bytes(16000*20))
subprocess.run([imageio_ffmpeg.get_ffmpeg_exe(),'-loglevel','error','-y','-f','lavfi','-i','testsrc2=size=640x360:rate=12','-t','15','-c:v','libx264','-pix_fmt','yuv420p',str(out/'sample.mp4')],check=True)

