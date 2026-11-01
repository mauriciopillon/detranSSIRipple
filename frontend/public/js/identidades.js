// Identidades no Indy-Besu (servico de credenciais): carteiras de teste,
// emissao e revogacao de CNH e CRLV.
const Identidades = (() => {
    function preencherDatalist(id, valores) {
        document.getElementById(id).innerHTML = valores.map((v) => `<option value="${esc(v)}">`).join('');
    }

    // selects de carteira, mantendo a escolha atual: .select-carteira tem o
    // nome da carteira como valor (emissao e solicitacao) e .select-did, o DID
    // (proprietario no cadastro do veiculo)
    function preencherCarteiras(carteiras) {
        document.querySelectorAll('.select-carteira, .select-did').forEach((select) => {
            const atual = select.value;
            const valor = select.classList.contains('select-did') ? 'did' : 'nome';
            select.innerHTML = '<option value="">Escolha a carteira</option>' + carteiras.map((c) =>
                `<option value="${esc(c[valor])}" data-did="${esc(c.did)}">${esc(c.nome)} · ${esc(c.did)}</option>`).join('');
            select.value = atual;
        });
    }

    function valores(v) {
        return Object.entries(v).filter(([k]) => k !== 'did_titular')
            .map(([k, val]) => `${esc(k)}: <strong>${esc(val)}</strong>`).join(' · ');
    }

    async function listar() {
        const tCarteiras = document.getElementById('tabela-carteiras');
        const tVcs = document.getElementById('tabela-vcs');
        const [carteiras, emitidas] = await Promise.all([
            apiGet('/api/identidades/carteiras'), apiGet('/api/identidades/emitidas')]);

        if (!carteiras.ok) linhaVazia(tCarteiras, 3, `Falha ao ler as carteiras: ${carteiras.dados.erro}`);
        else if (carteiras.dados.length === 0) linhaVazia(tCarteiras, 3, 'Nenhuma carteira criada.');
        else {
            tCarteiras.innerHTML = carteiras.dados.map((c) => `
                <tr>
                    <td class="fw-semibold">${esc(c.nome)}</td>
                    <td class="mono small">${esc(c.did)}</td>
                    <td class="small">${c.credenciais.map((v) => `<span class="mono">${esc(v.id)}</span> ${valores(v.valores)}`).join('<br>') || '—'}</td>
                </tr>`).join('');
        }
        if (carteiras.ok) preencherCarteiras(carteiras.dados);

        if (!emitidas.ok) linhaVazia(tVcs, 5, `Falha ao ler as credenciais: ${emitidas.dados.erro}`);
        else if (emitidas.dados.length === 0) linhaVazia(tVcs, 5, 'Nenhuma credencial emitida.');
        else {
            tVcs.innerHTML = emitidas.dados.map((v) => `
                <tr>
                    <td class="mono">${esc(v.id)}</td>
                    <td>${esc(v.carteira)}</td>
                    <td class="small">${valores(v.valores)}</td>
                    <td>${badge(v.revogada ? 'revogada' : 'ativa', v.revogada ? 'danger' : 'success')}</td>
                    <td class="text-end"><button class="btn btn-sm btn-outline-danger" data-revogar="${esc(v.tipo)}:${esc(v.indice)}"
                        ${v.revogada ? 'disabled' : ''}>Revogar</button></td>
                </tr>`).join('');
            preencherDatalist('lista-vcs', emitidas.dados.filter((v) => v.tipo === 'CRLV' && !v.revogada).map((v) => v.id));
        }
    }

    async function criarCarteira(e) {
        e.preventDefault();
        const form = e.target;
        const resp = await comBotao(form, () => apiPost('/api/identidades/carteiras', lerFormulario(form)));
        resultadoDaApi(form, resp, resp.ok
            ? `Carteira <strong>${esc(resp.dados.nome)}</strong> criada com o DID <span class="mono">${esc(resp.dados.did)}</span>.`
            : '');
        if (resp.ok) {
            form.reset();
            listar();
        }
    }

    async function emitir(e) {
        e.preventDefault();
        const form = e.target;
        const resp = await comBotao(form, () => apiPost('/api/identidades/emitir', lerFormulario(form)));
        resultadoDaApi(form, resp, resp.ok
            ? `<strong>${esc(resp.dados.id)}</strong> emitida para <span class="mono">${esc(resp.dados.titular)}</span>.`
            : '');
        if (resp.ok) listar();
    }

    async function revogar(tipoIndice) {
        const [tipo, indice] = tipoIndice.split(':');
        if (!confirm(`Revogar ${tipo}-${indice}? A revogação é publicada no Indy-Besu e não pode ser desfeita.`)) return;
        const painel = document.getElementById('vc-listar');
        const resp = await apiPost('/api/identidades/revogar', { tipo, indice });
        resultadoDaApi(painel, resp, resp.ok
            ? `<strong>${esc(resp.dados.id)}</strong> revogada.`
            : '');
        listar();
    }

    // campos do formulario de emissao conforme o tipo
    function trocarTipo() {
        const tipo = document.getElementById('select-tipo').value;
        document.querySelectorAll('#form-vc [data-tipo]').forEach((d) => {
            const ativo = d.dataset.tipo === tipo;
            d.classList.toggle('d-none', !ativo);
            d.querySelector('input').required = ativo;
        });
    }

    function iniciar() {
        document.getElementById('form-carteira').addEventListener('submit', criarCarteira);
        document.getElementById('form-vc').addEventListener('submit', emitir);
        document.getElementById('select-tipo').addEventListener('change', trocarTipo);
        document.getElementById('tabela-vcs').addEventListener('click', (e) => {
            const b = e.target.closest('button');
            if (b?.dataset.revogar) revogar(b.dataset.revogar);
        });
        trocarTipo();
    }

    return { iniciar, listar };
})();
