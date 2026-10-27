// Identidades: DIDs e VCs no ConsultaPartesTeste (no lugar do Indy).
const Identidades = (() => {
    function preencherDatalist(id, valores) {
        document.getElementById(id).innerHTML = valores.map((v) => `<option value="${esc(v)}">`).join('');
    }

    async function listar() {
        const tDids = document.getElementById('tabela-dids');
        const tVcs = document.getElementById('tabela-vcs');
        const [dids, vcs] = await Promise.all([apiGet('/api/identidades/dids'), apiGet('/api/identidades/vcs')]);

        if (!dids.ok) linhaVazia(tDids, 3, 'Falha ao ler o registro (Indy-Besu no ar?)');
        else if (dids.dados.length === 0) linhaVazia(tDids, 3, 'Nenhum DID gravado.');
        else {
            tDids.innerHTML = dids.dados.map((d) => `
                <tr>
                    <td class="mono">${esc(d.did)}</td>
                    <td>${badge(d.ativo ? 'ativo' : 'inativo', d.ativo ? 'success' : 'secondary')}</td>
                    <td class="mono text-break">${esc(d.hashDoc)}</td>
                </tr>`).join('');
            preencherDatalist('lista-dids', dids.dados.map((d) => d.did));
        }

        if (!vcs.ok) linhaVazia(tVcs, 3, 'Falha ao ler o registro (Indy-Besu no ar?)');
        else if (vcs.dados.length === 0) linhaVazia(tVcs, 3, 'Nenhuma VC gravada.');
        else {
            tVcs.innerHTML = vcs.dados.map((v) => `
                <tr>
                    <td class="mono">${esc(v.id)}</td>
                    <td>${badge(v.ativa ? 'ativa' : 'revogada', v.ativa ? 'success' : 'danger')}</td>
                    <td class="mono">${esc(v.emissor)}</td>
                </tr>`).join('');
            preencherDatalist('lista-vcs', vcs.dados.map((v) => v.id));
        }
    }

    async function gravarDID(e) {
        e.preventDefault();
        const form = e.target;
        const resp = await comBotao(form, () => apiPost('/api/identidades/dids', lerFormulario(form)));
        resultadoDaApi(form, resp, resp.ok
            ? `DID <strong>${esc(resp.dados.did)}</strong> gravado.<br><span class="mono">hash ${esc(resp.dados.hashDoc)}</span>`
            : '');
        if (resp.ok) {
            form.reset();
            listar();
        }
    }

    async function gravarVC(e) {
        e.preventDefault();
        const form = e.target;
        const resp = await comBotao(form, () => apiPost('/api/identidades/vcs', lerFormulario(form)));
        resultadoDaApi(form, resp, resp.ok ? `VC <strong>${esc(resp.dados.id)}</strong> gravada.` : '');
        if (resp.ok) {
            form.reset();
            listar();
        }
    }

    function iniciar() {
        document.getElementById('form-did').addEventListener('submit', gravarDID);
        document.getElementById('form-vc').addEventListener('submit', gravarVC);
    }

    return { iniciar, listar };
})();
