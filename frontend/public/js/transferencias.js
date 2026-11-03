// Transferencias: solicitacao e pedidos (a configuracao do processo e feita na
// subida, make configurar-processo).
const Transferencias = (() => {
    const CORES = { AGUARDANDO_PAGAMENTO: 'success' };

    function preencherPlacas(veiculos) {
        const select = document.getElementById('select-placa');
        const livres = veiculos.filter((v) => v.situacao === 'Regular');
        select.innerHTML = '<option value="">Escolha o veículo</option>' + livres.map((v) =>
            `<option value="${esc(v.placa)}" data-did="${esc(v.didProprietario)}">${esc(v.placa)} · ${esc(v.modelo)} · ${esc(v.didProprietario)}</option>`).join('');
    }

    // ao escolher o veiculo, sugere a carteira do proprietario como vendedor
    function sugerirVendedor() {
        const did = document.getElementById('select-placa').selectedOptions[0]?.dataset.did?.toLowerCase();
        const vendedor = document.getElementById('select-vendedor');
        const opcao = [...vendedor.options].find((o) => o.dataset.did && o.dataset.did.toLowerCase() === did);
        if (opcao) vendedor.value = opcao.value;
    }

    // credenciais que cada carteira usou na prova enviada ao Fabric
    function resumoProvas(usadas) {
        if (!usadas) return '';
        return Object.entries(usadas).map(([parte, lista]) =>
            `<br>${esc(parte)} provou ${(lista || []).map((u) => esc(u.id)).join(', ')}`).join('');
    }

    async function solicitar(e) {
        e.preventDefault();
        const form = e.target;
        const resp = await comBotao(form, () => apiPost('/api/transferencias/pedidos', lerFormulario(form)));
        if (resp.ok) {
            resultado(form, true, `Pedido <strong class="mono">${esc(resp.dados.pedidoID)}</strong> criado: provas aceitas pelo cc_transferencia, aguardando o pagamento. Acompanhe em <em>Listar pedidos</em>.`
                + resumoProvas(resp.dados.usadas));
        } else {
            const origem = resp.dados.etapa ? 'Nada foi enviado ao Fabric: ' : resp.dados.usadas ? 'Recusado pelo cc_transferencia: ' : '';
            resultado(form, false, `${origem}${esc(resp.dados.erro)}` + resumoProvas(resp.dados.usadas));
        }
        if (resp.ok) {
            listar();
            Veiculos.listar();
        }
    }

    async function listar() {
        const tbody = document.getElementById('tabela-pedidos');
        const { ok, dados } = await apiGet('/api/transferencias/pedidos');
        if (!ok) return linhaVazia(tbody, 5, 'Falha ao ler os pedidos (rede no ar?)');
        if (dados.length === 0) return linhaVazia(tbody, 5, 'Nenhum pedido.');
        tbody.innerHTML = dados.map((p) => `
            <tr>
                <td class="mono">${esc(p.id)}</td>
                <td>${esc(p.placa)}</td>
                <td class="mono small">${esc(p.didOrigem)} → ${esc(p.didComprador)}</td>
                <td>${badge(p.estado, CORES[p.estado] || 'secondary')}</td>
                <td class="text-end text-nowrap">
                    <button class="btn btn-sm btn-outline-secondary" data-detalhes="${esc(p.id)}">Detalhes</button>
                </td>
            </tr>`).join('');
    }

    async function detalhes(id) {
        const painel = document.getElementById('pedido-listar');
        const { ok, dados } = await apiGet(`/api/transferencias/pedidos/${encodeURIComponent(id)}`);
        if (!ok) return resultado(painel, false, esc(dados.erro));
        painel.querySelector('.resultado').innerHTML = '';
        document.getElementById('detalhe-id').textContent = id;
        document.getElementById('detalhe-json').textContent = JSON.stringify(dados, null, 2);
        document.getElementById('detalhe-pedido').classList.remove('d-none');
    }

    function iniciar() {
        document.getElementById('form-pedido').addEventListener('submit', solicitar);
        document.getElementById('select-placa').addEventListener('change', sugerirVendedor);
        document.getElementById('tabela-pedidos').addEventListener('click', (e) => {
            const b = e.target.closest('button');
            if (b?.dataset.detalhes) detalhes(b.dataset.detalhes);
        });
    }

    return { iniciar, listar, preencherPlacas };
})();
