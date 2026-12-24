# godot-android-mcp

Plugin para o editor Godot no Android que permite ao Claude ler, criar e rodar arquivos do seu projeto.

A versão 0.2 usa um intermediário gratuito na Cloudflare: o endereço é fixo e o Termux não é necessário. **Ainda não foi testada no Godot nem na Cloudflare.** A versão 0.1 (com Termux) está no histórico do repositório.

## 1. Publicar o intermediário (uma vez)

Crie uma conta gratuita na Cloudflare e toque no botão:

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/LoboVIII/godot-android-mcp/tree/main/worker)

Ao terminar, copie o endereço `https://....workers.dev`.

## 2. Instalar o plugin (em cada projeto)

1. Baixe o [godot_claude_mcp.zip](godot_claude_mcp.zip) e use **AssetLib → Importar**. O destino deve ser `res://addons/claude_mcp/`.
2. Ative em **Projeto → Configurações do Projeto → Plugins**.

## 3. Configurar (uma vez)

1. Em **Projeto → Ferramentas → Claude MCP**, cole o endereço do Worker e toque em **Conectar**.
2. Espere aparecer "Claude MCP: conectado." na aba **Saída**.
3. Abra o menu de novo e toque em **Copiar endereco do conector**.
4. No claude.ai, adicione um conector personalizado com esse endereço, sem OAuth.

Em projetos novos, basta o passo 2. Para usar, deixe o Godot visível (tela dividida).

## Segurança

- O endereço do conector é uma senha: quem o tiver pode alterar o projeto e gravar código que o editor executa. Não publique nem mande captura.
- O primeiro Godot que conectar registra o segredo no Worker. Conecte logo após publicar.
- Para redefinir (app reinstalado ou segredo vazado): mude `INSTANCE` no `wrangler.jsonc` do repositório que a Cloudflare criou na sua conta, apague `claude_mcp.cfg` nos dados do editor se o segredo vazou, e atualize o conector.

## Licença

[MIT](LICENSE)
