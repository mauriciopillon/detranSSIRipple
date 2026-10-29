// Transferencias: configuracao do processo, solicitacao e pedidos.
const Transferencias = (() => {
    const CORES = { AGUARDANDO_IDENTIDADE: 'warning', AGUARDANDO_PAGAMENTO: 'success' };
    const CORES_ACK = { PENDENTE: 'secondary', ACK: 'success', TIMEOUT: 'danger' };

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

    // resumo das duas verificacoes (aceitas ou a recusada)
    function resumoVerificacao(verificacao) {
        if (!verificacao) return '';
        return Object.entries(verificacao).map(([parte, { veredito, usadas }]) => {
            const usou = (usadas || []).map((u) => esc(u.id)).join(', ');
            return veredito.valida
                ? `<br>✔ ${esc(parte)}: <span class="mono">${esc(veredito.titular)}</span> provou ${usou}`
                : `<br>✘ ${esc(parte)}: ${esc(veredito.motivo)}`;
        }).join('');
    }

    async function carregarConfig() {
        const { ok, dados } = await apiGet('/api/transferencias/config');
        if (!ok) return;
        if (dados.didDetran) document.getElementById('did-detran').textContent = dados.didDetran;
        const campo = document.querySelector('#form-config [name=canalIndy]');
        if (!campo.value) campo.value = dados.atual?.canalIndy || dados.canalSugerido;
        document.getElementById('config-atual').innerHTML = dados.atual
            ? `Atual: porta <code>${esc(dados.atual.portaIBC)}</code>, channel <code>${esc(dados.atual.canalIndy)}</code>.`
            : '<span class="text-danger">Processo ainda não configurado.</span>';
    }

    async function configurar(e) {
        e.preventDefault();
        const form = e.target;
        const resp = await comBotao(form, () => apiPost('/api/transferencias/config', lerFormulario(form)));
        resultadoDaApi(form, resp, resp.ok ? `Processo configurado no channel <code>${esc(resp.dados.config.canalIndy)}</code>.` : '');
        if (resp.ok) carregarConfig();
    }

    async function solicitar(e) {
        e.preventDefault();
        const form = e.target;
        const resp = await comBotao(form, () => apiPost('/api/transferencias/pedidos', lerFormulario(form)));
        if (resp.ok) {
            resultado(form, true, `Pedido <strong class="mono">${esc(resp.dados.pedidoID)}</strong> criado, aguardando a identidade. Acompanhe em <em>Listar pedidos</em>.`
                + resumoVerificacao(resp.dados.verificacao));
        } else {
            resultado(form, false, `${resp.dados.etapa ? 'Recusado pelo front, nada foi enviado ao Fabric: ' : ''}${esc(resp.dados.erro)}`
                + resumoVerificacao(resp.dados.verificacao));
        }
        if (resp.ok) {
            listar();
            Veiculos.listar();
        }
    }

    async function listar() {
        const tbody = document.getElementById('tabela-pedidos');
        const { ok, dados } = await apiGet('/api/transferencias/pedidos');
        if (!ok) return linhaVazia(tbody, 6, 'Falha ao ler os pedidos (rede no ar?)');
        if (dados.length === 0) return linhaVazia(tbody, 6, 'Nenhum pedido.');
        tbody.innerHTML = dados.map((p) => `
            <tr>
                <td class="mono">${esc(p.id)}</td>
                <td>${esc(p.placa)}</td>
                <td class="mono small">${esc(p.didOrigem)} → ${esc(p.didComprador)}</td>
                <td>${badge(p.estado, CORES[p.estado] || 'secondary')}</td>
                <td>${esc(p.seqConsulta)}</td>
                <td class="text-end text-nowrap">
                    <button class="btn btn-sm btn-outline-secondary" data-detalhes="${esc(p.id)}">Detalhes</button>
                    <button class="btn btn-sm btn-primary" data-avancar="${esc(p.id)}"
                        ${p.estado === 'AGUARDANDO_IDENTIDADE' ? '' : 'disabled'}>Avançar</button>
                </td>
            </tr>`).join('');
    }

    // pedido + estado do ack, com a RespostaConsulta decodificada
    async function detalhes(id) {
        const painel = document.getElementById('pedido-listar');
        const { ok, dados } = await apiGet(`/api/transferencias/pedidos/${encodeURIComponent(id)}`);
        if (!ok) return resultado(painel, false, esc(dados.erro));
        painel.querySelector('.resultado').innerHTML = '';
        const estado = dados.ack?.estado || '?';
        document.getElementById('detalhe-id').textContent = id;
        document.getElementById('detalhe-ack').innerHTML = badge(estado, CORES_ACK[estado] || 'secondary')
            + (estado === 'PENDENTE' ? ' <span class="small text-secondary">aguardando o relayer (<code>make up-relayer</code>)</span>' : '');
        document.getElementById('detalhe-json').textContent = JSON.stringify(dados, null, 2);
        document.getElementById('detalhe-pedido').classList.remove('d-none');
    }

    async function avancar(id) {
        const painel = document.getElementById('pedido-listar');
        const resp = await apiPost(`/api/transferencias/pedidos/${encodeURIComponent(id)}/avancar`);
        resultadoDaApi(painel, resp, resp.ok
            ? `Pedido <span class="mono">${esc(id)}</span> agora está <strong>${esc(resp.dados.estado)}</strong>.`
            : '');
        if (resp.ok) listar();
    }

    function iniciar() {
        document.getElementById('form-config').addEventListener('submit', configurar);
        document.getElementById('form-pedido').addEventListener('submit', solicitar);
        document.getElementById('select-placa').addEventListener('change', sugerirVendedor);
        document.getElementById('tabela-pedidos').addEventListener('click', (e) => {
            const b = e.target.closest('button');
            if (b?.dataset.detalhes) detalhes(b.dataset.detalhes);
            if (b?.dataset.avancar) avancar(b.dataset.avancar);
        });
    }

    return { iniciar, listar, carregarConfig, preencherPlacas };
})();
