// ==========================================================================
// AETHERLINK HAND-SKETCHED WEB APP LOGIC & INTERACTIONS
// ==========================================================================

document.addEventListener('DOMContentLoaded', () => {
  // State
  let stagedFiles = [];
  let activeTransfers = [];
  let devices = [
    { id: '192.168.1.15', name: "Vishnu's S23 Ultra", icon: '📱', type: 'Android', ip: '192.168.1.15', status: 'Available' },
    { id: '192.168.1.28', name: "Vishnu's iPad Pro", icon: '💻', type: 'iOS', ip: '192.168.1.28', status: 'Available' },
    { id: '192.168.1.90', name: "Office Desktop PC", icon: '🖥️', type: 'Windows', ip: '192.168.1.90', status: 'Available' }
  ];

  // DOM Elements
  const dropZone = document.getElementById('drop-zone');
  const fileInput = document.getElementById('file-input');
  const browseBtn = document.getElementById('browse-btn');
  const stagedCard = document.getElementById('staged-card');
  const stagedCount = document.getElementById('staged-count');
  const stagedFilesList = document.getElementById('staged-files-list');
  const clearStagedBtn = document.getElementById('clear-staged-btn');
  const deviceSelectTarget = document.getElementById('device-select-target');
  const sendFilesBtn = document.getElementById('send-files-btn');
  const transfersList = document.getElementById('transfers-list');
  const clearTransfersBtn = document.getElementById('clear-transfers-btn');
  const devicesList = document.getElementById('devices-list');
  const themeToggleBtn = document.getElementById('theme-toggle-btn');
  const themeIcon = document.getElementById('theme-icon');
  const refreshIpBtn = document.getElementById('refresh-ip-btn');
  const localIpDisplay = document.getElementById('local-ip-display');

  // Modals
  const pairQrBtn = document.getElementById('pair-qr-btn');
  const qrModal = document.getElementById('qr-modal');
  const closeQrModal = document.getElementById('close-qr-modal');
  const closeQrModalBtn = document.getElementById('close-qr-modal-btn');
  
  const directIpBtn = document.getElementById('direct-ip-btn');
  const ipModal = document.getElementById('ip-modal');
  const closeIpModal = document.getElementById('close-ip-modal');
  const cancelIpBtn = document.getElementById('cancel-ip-btn');
  const connectIpBtn = document.getElementById('connect-ip-btn');
  const directIpInput = document.getElementById('direct-ip-input');

  // Init
  initTheme();
  renderDevices();
  drawRadar();
  drawQR();

  // Theme Toggle
  function initTheme() {
    const savedTheme = localStorage.getItem('aetherlink_theme') || 'dark';
    document.documentElement.setAttribute('data-theme', savedTheme);
    themeIcon.textContent = savedTheme === 'dark' ? '🎨' : '✏️';
  }

  themeToggleBtn.addEventListener('click', () => {
    const currentTheme = document.documentElement.getAttribute('data-theme');
    const newTheme = currentTheme === 'dark' ? 'light' : 'dark';
    document.documentElement.setAttribute('data-theme', newTheme);
    localStorage.setItem('aetherlink_theme', newTheme);
    themeIcon.textContent = newTheme === 'dark' ? '🎨' : '✏️';
  });

  // Refresh IP
  refreshIpBtn.addEventListener('click', () => {
    const ips = ['192.168.1.42', '10.0.0.15', '192.168.0.108'];
    const nextIp = ips[Math.floor(Math.random() * ips.length)];
    localIpDisplay.textContent = nextIp;
  });

  // Drag & Drop
  browseBtn.addEventListener('click', (e) => {
    e.stopPropagation();
    fileInput.click();
  });

  dropZone.addEventListener('click', () => {
    fileInput.click();
  });

  fileInput.addEventListener('change', (e) => {
    if (e.target.files.length > 0) {
      addFiles(Array.from(e.target.files));
    }
  });

  ['dragenter', 'dragover'].forEach(eventName => {
    dropZone.addEventListener(eventName, (e) => {
      e.preventDefault();
      dropZone.classList.add('drag-over');
    }, false);
  });

  ['dragleave', 'drop'].forEach(eventName => {
    dropZone.addEventListener(eventName, (e) => {
      e.preventDefault();
      dropZone.classList.remove('drag-over');
    }, false);
  });

  dropZone.addEventListener('drop', (e) => {
    const dt = e.dataTransfer;
    const files = dt.files;
    if (files.length > 0) {
      addFiles(Array.from(files));
    }
  });

  function addFiles(files) {
    files.forEach(f => {
      stagedFiles.push({
        id: Math.random().toString(36).substring(7),
        file: f,
        name: f.name,
        size: formatBytes(f.size)
      });
    });
    renderStagedFiles();
  }

  function renderStagedFiles() {
    if (stagedFiles.length === 0) {
      stagedCard.style.display = 'none';
      return;
    }

    stagedCard.style.display = 'flex';
    stagedCount.textContent = stagedFiles.length;
    stagedFilesList.innerHTML = '';

    stagedFiles.forEach(item => {
      const li = document.createElement('li');
      li.className = 'file-item';
      li.innerHTML = `
        <div class="file-info">
          <span>📄</span>
          <span class="file-name" title="${item.name}">${item.name}</span>
          <span class="file-size">(${item.size})</span>
        </div>
        <button class="btn-text-danger" data-id="${item.id}">✕</button>
      `;
      li.querySelector('button').addEventListener('click', () => {
        stagedFiles = stagedFiles.filter(x => x.id !== item.id);
        renderStagedFiles();
      });
      stagedFilesList.appendChild(li);
    });

    // Update target select dropdown options
    deviceSelectTarget.innerHTML = '<option value="">Select target device...</option>';
    devices.forEach(d => {
      const opt = document.createElement('option');
      opt.value = d.id;
      opt.textContent = `${d.name} (${d.ip})`;
      deviceSelectTarget.appendChild(opt);
    });
  }

  clearStagedBtn.addEventListener('click', () => {
    stagedFiles = [];
    renderStagedFiles();
  });

  // Send Action
  sendFilesBtn.addEventListener('click', () => {
    const targetId = deviceSelectTarget.value;
    const targetDevice = devices.find(d => d.id === targetId) || devices[0];

    if (stagedFiles.length === 0) return;

    stagedFiles.forEach(f => {
      initiateTransfer(f.name, f.file.size, targetDevice.name);
    });

    stagedFiles = [];
    renderStagedFiles();
  });

  function initiateTransfer(fileName, totalBytes, deviceName) {
    const transfer = {
      id: Math.random().toString(36).substring(7),
      fileName: fileName,
      totalBytes: totalBytes,
      transferred: 0,
      deviceName: deviceName,
      speed: (Math.random() * 25 + 15).toFixed(1), // MB/s
      progress: 0,
      status: 'Transferring'
    };

    activeTransfers.unshift(transfer);
    renderTransfers();

    // Progress Simulation
    const interval = setInterval(() => {
      transfer.progress += Math.floor(Math.random() * 15 + 10);
      if (transfer.progress >= 100) {
        transfer.progress = 100;
        transfer.status = 'Completed ✓';
        clearInterval(interval);
      }
      renderTransfers();
    }, 300);
  }

  function renderTransfers() {
    if (activeTransfers.length === 0) {
      transfersList.innerHTML = `
        <div class="empty-state">
          <p>No active transfers yet. Drop files above and tap a device to initiate high-speed transfer.</p>
        </div>
      `;
      return;
    }

    transfersList.innerHTML = '';
    activeTransfers.forEach(t => {
      const div = document.createElement('div');
      div.className = 'transfer-item';
      div.innerHTML = `
        <div class="transfer-top">
          <span class="file-name">${t.fileName} ➔ ${t.deviceName}</span>
          <span>${t.progress}%</span>
        </div>
        <div class="progress-bar-wrap">
          <div class="progress-bar-fill" style="width: ${t.progress}%;"></div>
        </div>
        <div class="transfer-bottom">
          <span>${t.status}</span>
          <span>${t.speed} MB/s</span>
        </div>
      `;
      transfersList.appendChild(div);
    });
  }

  clearTransfersBtn.addEventListener('click', () => {
    activeTransfers = [];
    renderTransfers();
  });

  // Devices Rendering
  function renderDevices() {
    devicesList.innerHTML = '';
    devices.forEach(d => {
      const div = document.createElement('div');
      div.className = 'device-row';
      div.innerHTML = `
        <div class="device-main">
          <div class="device-icon-box">${d.icon}</div>
          <div>
            <div class="device-name-text">${d.name}</div>
            <div class="device-ip-text">${d.ip} • P2P Ready</div>
          </div>
        </div>
        <button class="sketch-btn btn-secondary send-dev-btn" data-id="${d.id}">
          Send ➔
        </button>
      `;

      div.querySelector('.send-dev-btn').addEventListener('click', () => {
        if (stagedFiles.length === 0) {
          fileInput.click();
        } else {
          sendFilesBtn.click();
        }
      });

      devicesList.appendChild(div);
    });
  }

  // Draw Hand-Sketched Canvas Radar
  function drawRadar() {
    const canvas = document.getElementById('radar-canvas');
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    const width = canvas.width;
    const height = canvas.height;
    let angle = 0;

    function animate() {
      ctx.clearRect(0, 0, width, height);

      const isLight = document.documentElement.getAttribute('data-theme') === 'light';
      const strokeColor = isLight ? '#1A1A1A' : '#FFFFFF';
      const lineOpacity = isLight ? 0.3 : 0.4;

      const centerX = width / 2;
      const centerY = height / 2;

      // Draw hand-sketched concentric rings with dashed jitter
      [40, 75, 110].forEach(radius => {
        ctx.beginPath();
        ctx.arc(centerX, centerY, radius, 0, Math.PI * 2);
        ctx.strokeStyle = strokeColor;
        ctx.globalAlpha = lineOpacity;
        ctx.lineWidth = 1.2;
        ctx.setLineDash([4, 4]);
        ctx.stroke();
      });

      // Draw Radar Sweep Line
      ctx.setLineDash([]);
      ctx.beginPath();
      ctx.moveTo(centerX, centerY);
      ctx.lineTo(centerX + Math.cos(angle) * 110, centerY + Math.sin(angle) * 110);
      ctx.strokeStyle = strokeColor;
      ctx.globalAlpha = 0.8;
      ctx.lineWidth = 2;
      ctx.stroke();

      // Draw Central Self Node
      ctx.beginPath();
      ctx.arc(centerX, centerY, 6, 0, Math.PI * 2);
      ctx.fillStyle = strokeColor;
      ctx.globalAlpha = 1;
      ctx.fill();

      // Draw Peer Device Nodes
      const peerAngles = [0.8, 2.4, 4.2];
      const peerDistances = [55, 95, 80];

      peerAngles.forEach((a, i) => {
        const px = centerX + Math.cos(a) * peerDistances[i];
        const py = centerY + Math.sin(a) * peerDistances[i];

        ctx.beginPath();
        ctx.arc(px, py, 5, 0, Math.PI * 2);
        ctx.fillStyle = strokeColor;
        ctx.fill();

        ctx.beginPath();
        ctx.arc(px, py, 9, 0, Math.PI * 2);
        ctx.strokeStyle = strokeColor;
        ctx.lineWidth = 1;
        ctx.stroke();
      });

      angle += 0.02;
      requestAnimationFrame(animate);
    }

    animate();
  }

  // QR Canvas Drawing (Hand-sketched QR code simulation)
  function drawQR() {
    const canvas = document.getElementById('qr-canvas');
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    const size = 180;
    const cols = 15;
    const cellSize = size / cols;

    ctx.fillStyle = '#FFFFFF';
    ctx.fillRect(0, 0, size, size);

    ctx.fillStyle = '#000000';
    for (let r = 0; r < cols; r++) {
      for (let c = 0; c < cols; c++) {
        // Corner alignment boxes
        if ((r < 4 && c < 4) || (r < 4 && c >= cols - 4) || (r >= cols - 4 && c < 4)) {
          ctx.fillRect(c * cellSize, r * cellSize, cellSize, cellSize);
        } else if (Math.random() > 0.45) {
          ctx.fillRect(c * cellSize + 0.5, r * cellSize + 0.5, cellSize - 1, cellSize - 1);
        }
      }
    }
  }

  // Modals Event Listeners
  pairQrBtn.addEventListener('click', () => qrModal.classList.add('open'));
  closeQrModal.addEventListener('click', () => qrModal.classList.remove('open'));
  closeQrModalBtn.addEventListener('click', () => qrModal.classList.remove('open'));

  directIpBtn.addEventListener('click', () => ipModal.classList.add('open'));
  closeIpModal.addEventListener('click', () => ipModal.classList.remove('open'));
  cancelIpBtn.addEventListener('click', () => ipModal.classList.remove('open'));

  connectIpBtn.addEventListener('click', () => {
    const ip = directIpInput.value.trim();
    if (ip) {
      devices.push({
        id: ip,
        name: `Direct Peer (${ip})`,
        icon: '🌐',
        type: 'Network',
        ip: ip,
        status: 'Available'
      });
      renderDevices();
      ipModal.classList.remove('open');
      directIpInput.value = '';
    }
  });

  // Utility
  function formatBytes(bytes) {
    if (bytes === 0) return '0 Bytes';
    const k = 1024;
    const sizes = ['Bytes', 'KB', 'MB', 'GB'];
    const i = Math.floor(Math.log(bytes) / Math.log(k));
    return parseFloat((bytes / Math.pow(k, i)).toFixed(1)) + ' ' + sizes[i];
  }
});
