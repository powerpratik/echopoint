"""python3 preview.py in.mp4 out.webp   makes the silent, looping README version. Needs Pillow and ffmpeg."""
import subprocess, sys
from PIL import Image
W, H, FPS = 960, 540, 15
raw = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", sys.argv[1], "-vf", f"fps={FPS},scale={W}:{H}:flags=lanczos", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], capture_output=True, check=True).stdout
size = W * H * 3
frames = [Image.frombytes("RGB", (W, H), raw[i:i + size]) for i in range(0, len(raw), size)]
frames[0].save(sys.argv[2], save_all=True, append_images=frames[1:], duration=[(i + 1) * 1000 // FPS - i * 1000 // FPS for i in range(len(frames))], loop=0, quality=62, method=4)
