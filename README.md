# godot-android-mcp

Plugin para o editor Godot no Android que funciona como servidor MCP, para o Claude ler, criar e rodar arquivos do seu projeto pelo próprio celular.

Testado com Godot 4.8 stable: conexão, `project_info` e `list_files`. As demais ferramentas ainda não foram testadas.

## Requisitos

- Godot Editor para Android
- Termux (do F-Droid)
- Conta no claude.ai com conectores personalizados

## Instalação

1. Baixe o [godot_claude_mcp.zip](godot_claude_mcp.zip) e, no Godot, use **AssetLib → Importar**. Confira se o destino é `res://addons/claude_mcp/`.
2. Ative em **Projeto → Configurações do Projeto → Plugins → Claude MCP**.
3. Na aba **Saída**, copie o caminho secreto (`/mcp/...`).
4. No Termux:

```
pkg update
pkg install cloudflared
termux-wake-lock
cloudflared tunnel --url http://127.0.0.1:8765
```

5. No claude.ai, adicione um conector personalizado com o endereço `https://....trycloudflare.com` seguido do caminho secreto. Deixe o OAuth vazio.
6. Mantenha o Godot visível (tela dividida) ao usar. O Android pode pausá-lo em segundo plano.

## Ferramentas

| Ferramenta | O que faz |
|---|---|
| `project_info` | Nome, versão do Godot e cena principal |
| `list_files` | Lista arquivos em `res://` |
| `read_file` | Lê um arquivo de texto |
| `write_file` | Cria ou substitui um arquivo (guarda `.bak`) |
| `open_scene` | Abre uma cena |
| `run_project` | Roda a cena principal |
| `stop_project` | Para o jogo |

## Segurança

- Quem tiver o endereço completo pode ler e alterar o projeto, inclusive gravando código que o editor executa. **Nunca publique** o endereço nem o caminho secreto.
- Feche o túnel (CTRL + C) quando terminar.
- Para gerar um novo segredo, mude o nome em `TOKEN_FILE` no `plugin.gd` e reative o plugin.
- O endereço gratuito do túnel muda a cada reinício. Atualize o conector quando isso acontecer.

## Licença

[MIT](LICENSE)
