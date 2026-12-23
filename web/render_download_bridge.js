// Starts a browser download from a short-lived signed render URL.
// The browser cannot tell the page when the file has actually been saved to
// disk, so this only starts the download; the user confirms separately in the
// app before the cloud copy is deleted.
window.yokedInRenderDownload = {
  start: function (url, filename) {
    try {
      var link = document.createElement('a');
      link.href = url;
      link.download = filename || 'yoked_in_movie.mp4';
      link.rel = 'noopener';
      link.style.display = 'none';
      document.body.appendChild(link);
      link.click();
      setTimeout(function () {
        if (link.parentNode) link.parentNode.removeChild(link);
      }, 1000);
      return true;
    } catch (error) {
      console.error('Render download could not start', error);
      return false;
    }
  }
};
