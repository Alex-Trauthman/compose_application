let allRecords = [];
let currentPage = 1;
const itemsPerPage = 10;
let totalRecords = 0;

// Carregar e atualizar dados do painel
async function reloadData() {
    const reloadBtn = document.getElementById('reload-btn');
    if (reloadBtn) {
        reloadBtn.innerHTML = '🔄 Atualizando...';
        reloadBtn.disabled = true;
    }

    try {
        // 1. Buscar status do cluster
        const statusResponse = await fetch('/api/status');
        if (statusResponse.ok) {
            const statusData = await statusResponse.json();
            updateClusterUI(statusData);
        }

        // 2. Buscar registros (logs) para a página atual
        await fetchLogs();
    } catch (error) {
        console.error("Erro ao recarregar dados do painel:", error);
    } finally {
        if (reloadBtn) {
            reloadBtn.innerHTML = '🔄 Recarregar';
            reloadBtn.disabled = false;
        }
    }
}

async function fetchLogs() {
    try {
        const logsResponse = await fetch(`/dados?page=${currentPage}&limit=${itemsPerPage}`);
        if (logsResponse.ok) {
            const logsData = await logsResponse.json();
            allRecords = logsData.records || [];
            totalRecords = logsData.total || 0;
            renderLogs();
        }
    } catch (error) {
        console.error("Erro ao buscar logs do servidor:", error);
    }
}

// Atualizar cards de status do cluster
function updateClusterUI(data) {
    // Atualizar Apps
    for (const [appId, appStats] of Object.entries(data.apps)) {
        const indicator = document.getElementById(`${appId}-indicator`);
        const badge = document.getElementById(`${appId}-badge`);
        const reqsText = document.getElementById(`${appId}-reqs`);

        if (indicator && badge && reqsText) {
            if (appStats.status === 'ONLINE') {
                indicator.className = 'status-indicator online';
                badge.className = 'status-badge-small online';
                badge.textContent = 'ONLINE';
                reqsText.textContent = `${appStats.requests} reqs`;
            } else {
                indicator.className = 'status-indicator offline';
                badge.className = 'status-badge-small offline';
                badge.textContent = 'OFFLINE';
                reqsText.textContent = 'Indisponível';
            }
        }
    }

    // Atualizar Banco de Dados
    for (const [dbId, dbStats] of Object.entries(data.dbs)) {
        const uiId = dbId === 'db-replica2' ? 'db-failover' : dbId;
        const indicator = document.getElementById(`${uiId}-indicator`);
        const badge = document.getElementById(`${uiId}-badge`);
        const detailsText = document.getElementById(`${uiId}-details`);

        if (indicator && badge && detailsText) {
            if (dbStats.status === 'ONLINE') {
                indicator.className = 'status-indicator online';
                badge.className = 'status-badge-small online';
                badge.textContent = 'ONLINE';
                // Mostra leituras e escritas separadamente para todos os bancos
                detailsText.textContent = `Conexões: ${dbStats.connections} | Leituras: ${dbStats.reads} | Escritas: ${dbStats.writes}`;
            } else {
                indicator.className = 'status-indicator offline';
                badge.className = 'status-badge-small offline';
                badge.textContent = 'OFFLINE';
                detailsText.textContent = 'Desconectado';
            }
        }
    }
}

// Renderizar tabela de logs com paginação
function renderLogs() {
    const logsContainer = document.getElementById('logs-container');
    const prevBtn = document.getElementById('prev-btn');
    const nextBtn = document.getElementById('next-btn');
    const pageNumText = document.getElementById('page-num');

    if (!logsContainer) return;

    logsContainer.innerHTML = '';

    if (allRecords.length === 0) {
        logsContainer.innerHTML = '<p>Nenhum registro público encontrado.</p>';
        if (prevBtn) prevBtn.disabled = true;
        if (nextBtn) nextBtn.disabled = true;
        if (pageNumText) pageNumText.textContent = 'Página 0 de 0';
        return;
    }

    const totalPages = Math.ceil(totalRecords / itemsPerPage);
    if (currentPage > totalPages) currentPage = totalPages;
    if (currentPage < 1) currentPage = 1;

    // Renderizar registros já recebidos do backend
    allRecords.forEach(item => {
        const dateStr = item.criado_em ? new Date(item.criado_em).toLocaleString('pt-BR') : '';
        const logEntry = document.createElement('div');
        logEntry.className = 'log-entry';
        logEntry.innerHTML = `
            <span class="db-tag">#${item.id}</span> 
            <strong>${item.nome}</strong>: ${item.data}
            <small class="ip-info">IP Origem: ${item.ip} | ${dateStr}</small>
        `;
        logsContainer.appendChild(logEntry);
    });

    // Atualizar controles de paginação
    if (pageNumText) pageNumText.textContent = `Página ${currentPage} de ${totalPages}`;
    if (prevBtn) prevBtn.disabled = currentPage === 1;
    if (nextBtn) nextBtn.disabled = currentPage === totalPages || totalPages === 0;
}

async function prevPage() {
    if (currentPage > 1) {
        currentPage--;
        await fetchLogs();
    }
}

async function nextPage() {
    const totalPages = Math.ceil(totalRecords / itemsPerPage);
    if (currentPage < totalPages) {
        currentPage++;
        await fetchLogs();
    }
}

// Inicialização
document.addEventListener('DOMContentLoaded', () => {
    const prevBtn = document.getElementById('prev-btn');
    const nextBtn = document.getElementById('next-btn');
    const reloadBtn = document.getElementById('reload-btn');

    if (prevBtn) prevBtn.addEventListener('click', prevPage);
    if (nextBtn) nextBtn.addEventListener('click', nextPage);
    if (reloadBtn) reloadBtn.addEventListener('click', reloadData);

    // Carregar dados iniciais e definir auto-refresh a cada 5 segundos
    reloadData();
    setInterval(reloadData, 5000);
});
