(function () {
  'use strict';
  var path = location.pathname;
  var currentPath = path.replace(/\/index\.html$/, '/');
  document.querySelectorAll('.site-nav a').forEach(function (link) {
    var href = link.getAttribute('href');
    link.removeAttribute('aria-current');
    if (!href || href.charAt(0) === '#') return;
    var target = new URL(href, location.href).pathname.replace(/\/index\.html$/, '/');
    var current = target === '/' ? currentPath === '/' : currentPath.indexOf(target) === 0;
    if (current) link.setAttribute('aria-current', 'page');
  });
  var toggle = document.querySelector('.nav-toggle');
  var nav = document.querySelector('.site-nav');
  if (toggle && nav) {
    toggle.addEventListener('click', function () {
      var open = nav.classList.toggle('open');
      toggle.setAttribute('aria-expanded', String(open));
    });
    nav.addEventListener('click', function (event) {
      if (event.target.closest('a')) {
        nav.classList.remove('open');
        toggle.setAttribute('aria-expanded', 'false');
      }
    });
  }
  document.querySelectorAll('table').forEach(function (table) {
    var headers = Array.prototype.map.call(table.querySelectorAll('thead th'), function (th) { return th.textContent.trim(); });
    table.querySelectorAll('tbody tr').forEach(function (row) {
      Array.prototype.forEach.call(row.cells, function (cell, index) {
        if (headers[index]) cell.setAttribute('data-label', headers[index]);
      });
    });
  });

  function showStatus(message) {
    var node = document.getElementById('copy-status');
    if (!node) return;
    node.textContent = message;
  }
  function legacyCopy(text) {
    var area = document.createElement('textarea');
    area.value = text;
    area.setAttribute('readonly', '');
    area.style.position = 'fixed';
    area.style.opacity = '0';
    document.body.appendChild(area);
    area.select();
    var copied = false;
    try { copied = document.execCommand('copy'); } catch (_) { copied = false; }
    area.remove();
    return copied;
  }
  document.querySelectorAll('[data-copy]').forEach(function (button) {
    button.addEventListener('click', function () {
      var source = document.querySelector(button.getAttribute('data-copy'));
      if (!source) return;
      var text = source.textContent.trim();
      if (navigator.clipboard && window.isSecureContext) {
        navigator.clipboard.writeText(text).then(function () {
          showStatus('安装命令已复制，可以粘贴到 Open Minis。');
          var original = button.textContent;
          button.textContent = '已复制';
          setTimeout(function () { button.textContent = original; }, 1800);
        }).catch(function () { showStatus(legacyCopy(text) ? '安装命令已复制。' : '自动复制失败，请长按上方命令手动复制。'); });
      } else {
        showStatus(legacyCopy(text) ? '安装命令已复制。' : '自动复制失败，请长按上方命令手动复制。');
      }
    });
  });

  var status = document.getElementById('system-status');
  if (status) {
    var match = navigator.userAgent.match(/OS (\d+)[._](\d+)/);
    var text;
    if (!/iPhone|iPad|iPod/.test(navigator.userAgent)) {
      text = '请在 iPhone 或 iPad 的 Safari 中打开本页；当前浏览器不是 iOS。';
    } else if (match && Number(match[1]) >= 27) {
      text = '检测到 iOS 27 及以上：已有 Open Minis 的用户可按下方流程全程免电脑安装。';
    } else if (match) {
      text = '检测到 iOS ' + match[1] + '：可以安装 TreeNB，但旧系统首次生成配对文件仍需电脑。';
    } else {
      text = '无法确认 iOS 版本：可以下载 IPA；首次配对是否需要电脑请查看下方路径说明。';
    }
    status.textContent = text;
  }

  var sideinstallerStatus = document.getElementById('sideinstaller-status');
  var sideinstallerInstall = document.getElementById('sideinstaller-install');
  var sideinstallerWeb = document.getElementById('sideinstaller-web');
  if (sideinstallerStatus) {
    var isIOSDevice = /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
    var sideinstallerMatch = navigator.userAgent.match(/OS (\d+)[._](\d+)/);
    var sideinstallerText;
    if (!isIOSDevice) {
      sideinstallerText = '请在 iPhone 或 iPad 上打开本页，再使用 SideInstaller 导入候选 IPA。';
    } else if (sideinstallerMatch) {
      var major = Number(sideinstallerMatch[1]);
      var minor = Number(sideinstallerMatch[2]);
      if (major >= 27) {
        sideinstallerText = '检测到 iOS ' + major + '：SideInstaller 可在设备端完成配对；安装工具后不需要电脑。';
      } else if (major === 26 && minor >= 4) {
        sideinstallerText = '检测到 iOS 26.' + minor + '：需要先用电脑准备一次远程配对文件。';
      } else if (major > 17 || (major === 17 && minor >= 4)) {
        sideinstallerText = '检测到 iOS ' + major + (major === 17 ? '.' + minor : '') + '：可导入候选包，但首次配对文件仍需电脑。';
      } else {
        sideinstallerText = '检测到 iOS ' + major + '.' + minor + '：低于 SideInstaller 的 iOS 17.4 最低要求，请使用下方原有路径。';
      }
    } else {
      sideinstallerText = '无法确认 iOS 版本：可先下载候选 IPA；是否免电脑请查看下方系统对应表。';
    }
    sideinstallerStatus.textContent = sideinstallerText;
    if (sideinstallerInstall && sideinstallerWeb && isIOSDevice) {
      var ipaUrl = new URL('downloads/TreeNB-202611291023-unsigned.ipa', location.href).href;
      sideinstallerInstall.href = 'sideinstaller://install?url=' + encodeURIComponent(ipaUrl);
      sideinstallerWeb.href = 'https://sideinstaller.net/open.html?url=' + encodeURIComponent(ipaUrl);
    }
  }

  var search = document.getElementById('error-search');
  var resultCount = document.getElementById('result-count');
  var empty = document.getElementById('search-empty');
  if (search) {
    search.addEventListener('input', function () {
      var needle = search.value.trim().toLowerCase();
      var visible = 0;
      document.querySelectorAll('.error-card').forEach(function (card) {
        var match = !needle || card.textContent.toLowerCase().indexOf(needle) !== -1;
        card.hidden = !match;
        if (match) visible += 1;
      });
      resultCount.textContent = visible + ' 条结果';
      empty.hidden = visible !== 0;
    });
    document.querySelectorAll('.error-card').forEach(function (card) {
      card.addEventListener('toggle', function () {
        if (!card.open) return;
        document.querySelectorAll('.error-card[open]').forEach(function (other) {
          if (other !== card) other.open = false;
        });
      });
    });
  }

  var canvas = document.getElementById('matrix');
  if (canvas && !window.matchMedia('(prefers-reduced-motion: reduce)').matches) {
    var context = canvas.getContext('2d');
    var columns = [];
    function resize() {
      canvas.width = Math.floor(window.innerWidth / 22);
      canvas.height = Math.floor(window.innerHeight / 22);
      columns = Array(canvas.width).fill(0);
      context.font = '10px monospace';
    }
    function draw() {
      context.fillStyle = 'rgba(3,7,4,.16)';
      context.fillRect(0, 0, canvas.width, canvas.height);
      context.fillStyle = '#55ff88';
      columns.forEach(function (value, index) {
        var next = value || Math.random() * 20;
        context.fillText(Math.random() > .5 ? '0' : '1', index * 22, next * 22);
        columns[index] = next > canvas.height || Math.random() > .975 ? 0 : next + 1;
      });
    }
    resize();
    window.addEventListener('resize', resize);
    window.setInterval(draw, 120);
  }
})();
