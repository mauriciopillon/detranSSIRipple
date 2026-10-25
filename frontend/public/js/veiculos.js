// Veiculos: cadastro e listagem dos veiculos do cc_veiculo.
const Veiculos = (() => {
    async function listar() {
        const tbody = document.getElementById('tabela-veiculos');
        const { ok, dados } = await apiGet('/api/veiculos');
        if (!ok) return linhaVazia(tbody, 8, 'Falha ao ler os veículos (rede no ar?)');
        Transferencias.preencherPlacas(dados);
        if (dados.length === 0) return linhaVazia(tbody, 8, 'Nenhum veículo cadastrado.');
        tbody.innerHTML = dados.map((v) => `
            <tr>
                <td class="fw-semibold">${esc(v.placa)}</td>
                <td>${esc(v.modelo)}</td>
                <td>${esc(v.anoFabricacao)}</td>
                <td>${esc(v.cor)}</td>
                <td class="mono">${esc(v.didProprietario)}</td>
                <td class="mono">${esc(v.vcCRLVID)}</td>
                <td>${badge(v.situacao, v.situacao === 'Regular' ? 'success' : 'warning')}</td>
                <td class="mono">${esc(v.pedidoAbertoID)}</td>
            </tr>`).join('');
    }

    async function cadastrar(e) {
        e.preventDefault();
        const form = e.target;
        const campos = lerFormulario(form);
        const resp = await comBotao(form, () => apiPost('/api/veiculos', campos));
        resultadoDaApi(form, resp, `Veículo <strong>${esc(campos.placa)}</strong> cadastrado.`);
        if (resp.ok) {
            form.reset();
            listar();
        }
    }

    function iniciar() {
        document.getElementById('form-veiculo').addEventListener('submit', cadastrar);
    }

    return { iniciar, listar };
})();
