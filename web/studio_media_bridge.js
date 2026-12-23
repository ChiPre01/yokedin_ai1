/*
 * Yoked In Studio — browser media bridge.
 *
 * Local-only helpers the Flutter side cannot express cleanly with HTML
 * elements: metadata probing, frame extraction to raw pixels, audio decoding to
 * PCM WAV, object URLs for the user's own picked files, and project JSON in
 * localStorage.
 *
 * Nothing here fetches from, or uploads to, a server: every URL is a blob the
 * page made from a file the user chose.
 */
(function () {
  'use strict';

  var bridge = {};

  function withTimeout(promise, ms, label) {
    return new Promise(function (resolve, reject) {
      var timer = setTimeout(function () {
        reject(new Error((label || 'media') + ' timed out'));
      }, ms);
      promise.then(
        function (value) {
          clearTimeout(timer);
          resolve(value);
        },
        function (error) {
          clearTimeout(timer);
          reject(error);
        }
      );
    });
  }

  function loadVideo(url) {
    return withTimeout(
      new Promise(function (resolve, reject) {
        var video = document.createElement('video');
        video.preload = 'auto';
        video.muted = true;
        video.playsInline = true;
        video.setAttribute('playsinline', '');
        video.crossOrigin = 'anonymous';
        video.onloadedmetadata = function () {
          resolve(video);
        };
        video.onerror = function () {
          reject(new Error('This video could not be read in the browser.'));
        };
        video.src = url;
        video.load();
      }),
      20000,
      'video metadata'
    );
  }

  function loadAudio(url) {
    return withTimeout(
      new Promise(function (resolve, reject) {
        var audio = document.createElement('audio');
        audio.preload = 'metadata';
        audio.onloadedmetadata = function () {
          resolve(audio);
        };
        audio.onerror = function () {
          reject(new Error('This audio file could not be read.'));
        };
        audio.src = url;
        audio.load();
      }),
      20000,
      'audio metadata'
    );
  }

  function loadImage(url) {
    return withTimeout(
      new Promise(function (resolve, reject) {
        var image = new Image();
        image.onload = function () {
          resolve(image);
        };
        image.onerror = function () {
          reject(new Error('This picture could not be read.'));
        };
        image.src = url;
      }),
      20000,
      'picture'
    );
  }

  // ---- Locally persisted media (IndexedDB) -------------------------------
  // Imported files are kept in the browser's own IndexedDB so a project can be
  // reopened after a reload. IndexedDB is on this device only: nothing here
  // sends bytes anywhere, and the entries are deleted with their project.

  var DB_NAME = 'yoked_in_studio_media';
  var DB_STORE = 'media';
  var dbPromise = null;
  var urlCache = {};

  function openDb() {
    if (dbPromise) return dbPromise;
    dbPromise = new Promise(function (resolve, reject) {
      if (!window.indexedDB) {
        reject(new Error('This browser has no local media storage.'));
        return;
      }
      var request = window.indexedDB.open(DB_NAME, 1);
      request.onupgradeneeded = function () {
        var db = request.result;
        if (!db.objectStoreNames.contains(DB_STORE)) {
          db.createObjectStore(DB_STORE);
        }
      };
      request.onsuccess = function () {
        resolve(request.result);
      };
      request.onerror = function () {
        reject(request.error || new Error('Local media storage failed.'));
      };
    });
    return dbPromise;
  }

  function tx(mode, work) {
    return openDb().then(function (db) {
      return new Promise(function (resolve, reject) {
        var transaction = db.transaction(DB_STORE, mode);
        var store = transaction.objectStore(DB_STORE);
        var request = work(store);
        transaction.oncomplete = function () {
          resolve(request ? request.result : undefined);
        };
        transaction.onerror = function () {
          reject(transaction.error || new Error('Local media storage failed.'));
        };
      });
    });
  }

  function mediaKey(path) {
    return path.indexOf('studio-media://') === 0 ? path.slice(15) : '';
  }

  function resolvePath(path) {
    var key = mediaKey(path);
    if (!key) return Promise.resolve(path);
    if (urlCache[key]) return Promise.resolve(urlCache[key]);
    return tx('readonly', function (store) {
      return store.get(key);
    }).then(function (blob) {
      if (!blob) throw new Error('This media is no longer on this device.');
      var url = URL.createObjectURL(blob);
      urlCache[key] = url;
      return url;
    });
  }

  bridge.persist = function (bytes, mime) {
    var key = 'm' + Date.now().toString(36) + Math.random().toString(36).slice(2, 10);
    var blob = new Blob([bytes], { type: mime || 'application/octet-stream' });
    return tx('readwrite', function (store) {
      return store.put(blob, key);
    }).then(function () {
      return 'studio-media://' + key;
    });
  };

  bridge.mediaExists = function (path) {
    var key = mediaKey(path);
    if (!key) {
      return fetch(path, { method: 'HEAD' })
        .then(function (response) { return response.ok; })
        .catch(function () { return false; });
    }
    return tx('readonly', function (store) {
      return store.getKey(key);
    }).then(function (found) {
      return Boolean(found);
    }).catch(function () {
      return false;
    });
  };

  bridge.mediaDelete = function (path) {
    var key = mediaKey(path);
    if (!key) return Promise.resolve(false);
    if (urlCache[key]) {
      try { URL.revokeObjectURL(urlCache[key]); } catch (error) { /* gone */ }
      delete urlCache[key];
    }
    return tx('readwrite', function (store) {
      return store.delete(key);
    }).then(function () { return true; }).catch(function () { return false; });
  };

  function probeUrl(path, kind) {
    if (kind === 'image') {
      return loadImage(path).then(function (image) {
        return {
          durationMs: 0,
          width: image.naturalWidth || image.width || 0,
          height: image.naturalHeight || image.height || 0,
          hasAudio: false,
        };
      });
    }

    if (kind === 'audio') {
      return loadAudio(path).then(function (audio) {
        var duration = isFinite(audio.duration) ? audio.duration * 1000 : 0;
        return {
          durationMs: Math.round(duration),
          width: 0,
          height: 0,
          hasAudio: true,
        };
      });
    }

    return loadVideo(path).then(function (video) {
      var duration = isFinite(video.duration) ? video.duration * 1000 : 0;
      var hasAudio = true;
      try {
        if (video.audioTracks && typeof video.audioTracks.length === 'number') {
          hasAudio = video.audioTracks.length > 0;
        } else if (typeof video.mozHasAudio === 'boolean') {
          hasAudio = video.mozHasAudio;
        }
      } catch (error) {
        hasAudio = true;
      }

      return {
        durationMs: Math.round(duration),
        width: video.videoWidth || 0,
        height: video.videoHeight || 0,
        hasAudio: hasAudio,
      };
    });
  }

  bridge.probe = function (path, kind) {
    return resolvePath(path).then(function (url) {
      return probeUrl(url, kind);
    });
  };

  function seek(video, seconds) {
    return withTimeout(
      new Promise(function (resolve) {
        var target = Math.max(0, seconds);
        if (isFinite(video.duration) && video.duration > 0) {
          target = Math.min(target, Math.max(0, video.duration - 0.04));
        }

        if (Math.abs(video.currentTime - target) < 0.0005) {
          resolve();
          return;
        }

        var done = false;
        function finish() {
          if (done) return;
          done = true;
          video.removeEventListener('seeked', finish);
          resolve();
        }
        video.addEventListener('seeked', finish);
        video.currentTime = target;
        // Some browsers do not fire seeked for a frame that is already
        // decoding; the timeout keeps export moving instead of hanging.
        setTimeout(finish, 1200);
      }),
      3000,
      'video seek'
    );
  }

  function frameUrl(path, timeMs, width, height) {
    width = Math.max(2, Math.min(4096, Math.round(width)));
    height = Math.max(2, Math.min(4096, Math.round(height)));

    return loadVideo(path)
      .then(function (video) {
        return seek(video, timeMs / 1000).then(function () {
          var sourceWidth = video.videoWidth || width;
          var sourceHeight = video.videoHeight || height;
          var scale = Math.min(width / sourceWidth, height / sourceHeight);
          var drawWidth = Math.max(2, Math.round(sourceWidth * scale));
          var drawHeight = Math.max(2, Math.round(sourceHeight * scale));

          var canvas = document.createElement('canvas');
          canvas.width = drawWidth;
          canvas.height = drawHeight;
          var context = canvas.getContext('2d', { willReadFrequently: true });
          context.drawImage(video, 0, 0, drawWidth, drawHeight);
          var data = context.getImageData(0, 0, drawWidth, drawHeight).data;
          return { width: drawWidth, height: drawHeight, data: data };
        });
      });
  }

  bridge.frame = function (path, timeMs, width, height) {
    return resolvePath(path).then(function (url) {
      return frameUrl(url, timeMs, width, height);
    });
  };

  bridge.readBytes = function (path) {
    return resolvePath(path)
      .then(function (url) { return fetch(url); })
      .then(function (response) {
        if (!response.ok) throw new Error('The file could not be read.');
        return response.arrayBuffer();
      });
  };

  bridge.objectUrl = function (bytes, mime) {
    var blob = new Blob([bytes], { type: mime || 'application/octet-stream' });
    return Promise.resolve(URL.createObjectURL(blob));
  };

  bridge.revokeUrl = function (url) {
    try {
      URL.revokeObjectURL(url);
    } catch (error) {
      /* already gone */
    }
    return true;
  };

  function encodeWav(channels, sampleRate) {
    var frames = channels.length > 0 ? channels[0].length : 0;
    var channelCount = channels.length;
    var dataBytes = frames * channelCount * 2;
    var buffer = new ArrayBuffer(44 + dataBytes);
    var view = new DataView(buffer);

    function writeString(offset, text) {
      for (var i = 0; i < text.length; i += 1) {
        view.setUint8(offset + i, text.charCodeAt(i));
      }
    }

    writeString(0, 'RIFF');
    view.setUint32(4, 36 + dataBytes, true);
    writeString(8, 'WAVE');
    writeString(12, 'fmt ');
    view.setUint32(16, 16, true);
    view.setUint16(20, 1, true);
    view.setUint16(22, channelCount, true);
    view.setUint32(24, sampleRate, true);
    view.setUint32(28, sampleRate * channelCount * 2, true);
    view.setUint16(32, channelCount * 2, true);
    view.setUint16(34, 16, true);
    writeString(36, 'data');
    view.setUint32(40, dataBytes, true);

    var offset = 44;
    for (var frame = 0; frame < frames; frame += 1) {
      for (var channel = 0; channel < channelCount; channel += 1) {
        var sample = Math.max(-1, Math.min(1, channels[channel][frame] || 0));
        view.setInt16(offset, sample < 0 ? sample * 0x8000 : sample * 0x7fff, true);
        offset += 2;
      }
    }

    return buffer;
  }

  bridge.pcm = function (path) {
    return resolvePath(path)
      .then(function (url) { return fetch(url); })
      .then(function (response) {
        if (!response.ok) throw new Error('The audio could not be read.');
        return response.arrayBuffer();
      })
      .then(function (data) {
        var AudioContext = window.AudioContext || window.webkitAudioContext;
        if (!AudioContext) {
          throw new Error('This browser has no audio decoder.');
        }
        var context = new AudioContext();
        return context.decodeAudioData(data.slice(0)).then(function (buffer) {
          var channelCount = Math.min(2, buffer.numberOfChannels);
          var channels = [];
          for (var channel = 0; channel < channelCount; channel += 1) {
            channels.push(buffer.getChannelData(channel));
          }

          if (buffer.numberOfChannels > 2) {
            // Downmix to stereo rather than dropping channels.
            var left = new Float32Array(buffer.length);
            var right = new Float32Array(buffer.length);
            for (var index = 0; index < buffer.length; index += 1) {
              for (var source = 0; source < buffer.numberOfChannels; source += 1) {
                var value = buffer.getChannelData(source)[index];
                if (source % 2 === 0) left[index] += value;
                else right[index] += value;
              }
              left[index] /= buffer.numberOfChannels / 2;
              right[index] /= buffer.numberOfChannels / 2;
            }
            channels = [left, right];
          }

          var wav = encodeWav(channels, buffer.sampleRate);
          if (context.close) context.close();
          return wav;
        });
      });
  };

  // ---- Project JSON in localStorage -------------------------------------
  // Small, local and per-browser. Original media is never stored here.

  bridge.storageGet = function (key) {
    try {
      return window.localStorage.getItem(key) || '';
    } catch (error) {
      return '';
    }
  };

  bridge.storageSet = function (key, value) {
    try {
      window.localStorage.setItem(key, value);
      return true;
    } catch (error) {
      return false;
    }
  };

  bridge.storageRemove = function (key) {
    try {
      window.localStorage.removeItem(key);
      return true;
    } catch (error) {
      return false;
    }
  };

  bridge.storageKeys = function (prefix) {
    var keys = [];
    try {
      for (var index = 0; index < window.localStorage.length; index += 1) {
        var key = window.localStorage.key(index);
        if (key && key.indexOf(prefix) === 0) keys.push(key);
      }
    } catch (error) {
      return [];
    }
    return keys;
  };

  window.studioMediaBridge = bridge;
})();
