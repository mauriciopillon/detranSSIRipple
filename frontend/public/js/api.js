// Helpers comuns: chamada a API, resultado de cada formulario, escape de HTML
// para os valores vindos do ledger e leitura de formularios.

// chama a API e devolve { ok, dados }; erro de rede vira { ok: false }
async function api(url, opcoes = {}) {
    try {
        const res = await fetch(url, opcoes);
        return { ok: res.ok, dados: await res.json() };
    } catch (err) {
        return { ok: false, dados: { erro: err.message } };
    }
}

const apiGet = (url) => api(url);

const apiPost = (url, corpo) => api(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(corpo || {}),
});

// valores vindos do ledger passam por aqui antes de ir para o HTML
function esc(valor) {
    return String(valor ?? '').replace(/[&<>"']/g, (c) => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
    }[c]));
}

// mostra o resultado de uma operacao no .resultado dentro de `alvo`
// (formulario ou painel); `html` ja vem escapado por quem chama
function resultado(alvo, ok, html) {
    const caixa = alvo.querySelector('.resultado');
    caixa.innerHTML = `<div class="alert alert-${ok ? 'success' : 'danger'} mb-0 small">${html}</div>`;
}

// resultado padrao: mensagem de sucesso ou o erro devolvido pela API
function resultadoDaApi(alvo, { ok, dados }, sucesso) {
    resultado(alvo, ok, ok ? sucesso : esc(dados.erro || 'Falha na operação'));
}

// campos do formulario em objeto; checkbox vira booleano
function lerFormulario(form) {
    const obj = Object.fromEntries(new FormData(form));
    form.querySelectorAll('input[type=checkbox]').forEach((c) => { obj[c.name] = c.checked; });
    return obj;
}

// desabilita o botao enquanto a operacao roda (escrita no ledger leva segundos)
async function comBotao(form, operacao) {
    const botao = form.querySelector('button');
    botao.disabled = true;
    try {
        return await operacao();
    } finally {
        botao.disabled = false;
    }
}

function linhaVazia(tbody, colunas, texto) {
    tbody.innerHTML = `<tr><td colspan="${colunas}" class="text-secondary text-center small py-3">${esc(texto)}</td></tr>`;
}

function badge(texto, cor) {
    return `<span class="badge estado text-bg-${cor}">${esc(texto)}</span>`;
}
