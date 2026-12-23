// Local sink for validation spikes: receives benchmark JSON and encoded media
// from headless Chrome, writes them to disk for inspection.
const http = require('http');
const fs = require('fs');
const path = require('path');

const OUT = __dirname;
const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': '*',
  'Access-Control-Allow-Methods': 'POST, GET, OPTIONS',
};

const server = http.createServer((req, res) => {
  if (req.method === 'OPTIONS') {
    res.writeHead(204, cors);
    return res.end();
  }
  if (req.method === 'POST') {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      const body = Buffer.concat(chunks);
      const name = req.url.startsWith('/video')
        ? `probe_video_${Date.now()}.mp4`
        : req.url.startsWith('/results')
          ? 'bench_web_results.json'
          : `upload_${Date.now()}.bin`;
      fs.writeFileSync(path.join(OUT, name), body);
      console.log(`wrote ${name} (${body.length} bytes)`);
      res.writeHead(200, { ...cors, 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: true, bytes: body.length, name }));
    });
    return;
  }
  res.writeHead(200, { ...cors, 'Content-Type': 'text/plain' });
  res.end('sink ok');
});

server.listen(8099, '127.0.0.1', () => console.log('sink on 8099'));
