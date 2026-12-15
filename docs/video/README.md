# The explainer video

Everything is drawn and composed in code, so anyone can improve it. You need macOS, Google Chrome, Node 22+, ffmpeg, and Python with numpy and Pillow.

```bash
python3 music.py /tmp/music.wav
node render.mjs ../echopoint.mp4 /tmp/music.wav
python3 preview.py ../echopoint.mp4 ../echopoint.webp
```

To preview, open `scene.html#play` in a browser. It is an animation, not a recording, and it says so on screen. Please keep that label.
