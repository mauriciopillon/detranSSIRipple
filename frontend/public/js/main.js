// Navegacao (area no topo, operacao na barra lateral) e carga inicial.
document.addEventListener('DOMContentLoaded', () => {
    Veiculos.iniciar();
    Identidades.iniciar();
    Transferencias.iniciar();

    // listas recarregadas ao abrir o painel delas
    const aoAbrir = {
        'veiculo-listar': Veiculos.listar,
        artefatos: Identidades.artefatos,
        'carteira-listar': Identidades.listar,
        'vc-emitir': Identidades.listar,
        'vc-listar': Identidades.listar,
        'pedido-listar': Transferencias.listar,
        'pedido-solicitar': () => { Veiculos.listar(); Identidades.listar(); },
        config: Transferencias.carregarConfig,
    };

    function abrirPainel(id) {
        document.querySelectorAll('.painel').forEach((p) => p.classList.toggle('ativo', p.id === id));
        document.querySelectorAll('.sidebar-link').forEach((l) => l.classList.toggle('ativo', l.dataset.painel === id));
        if (aoAbrir[id]) aoAbrir[id]();
    }

    // trocar de area mostra a barra lateral dela e abre a primeira operacao
    function abrirArea(area) {
        document.querySelectorAll('.area-btn').forEach((b) => b.classList.toggle('ativo', b.dataset.area === area));
        document.querySelectorAll('.sidebar').forEach((s) => s.classList.toggle('d-none', s.dataset.area !== area));
        const primeiro = document.querySelector(`.sidebar[data-area="${area}"] .sidebar-link`);
        abrirPainel(primeiro.dataset.painel);
    }

    document.querySelectorAll('.area-btn').forEach((b) => b.addEventListener('click', () => abrirArea(b.dataset.area)));
    document.querySelectorAll('.sidebar-link').forEach((l) => l.addEventListener('click', () => abrirPainel(l.dataset.painel)));

    // botoes "Atualizar" das listas
    const acoes = {
        'listar-veiculos': Veiculos.listar,
        'listar-identidades': Identidades.listar,
        'listar-artefatos': Identidades.artefatos,
        'listar-pedidos': Transferencias.listar,
    };
    document.querySelectorAll('[data-acao]').forEach((b) => b.addEventListener('click', () => acoes[b.dataset.acao]()));

    // carga inicial: carteiras e CRLVs (selects e datalists), placas livres e
    // DID do Detran
    Identidades.listar();
    Veiculos.listar();
    Transferencias.carregarConfig();
});
