// Alerta Infra - aviso na bandeja do Windows quando cai link/switch (Zabbix),
// quando a temperatura do data center sobe, quando o WhatsApp da Evolution cai,
// e mostra as mensagens que a Evolution manda nos grupos de alerta.
//
// Compilar (nao precisa instalar nada, o compilador vem com o Windows):
//   compilar.bat

using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Media;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: System.Reflection.AssemblyTitle("Alerta Infra")]
[assembly: System.Reflection.AssemblyProduct("Alerta Infra")]
[assembly: System.Reflection.AssemblyVersion("1.1.0.0")]

namespace AlertaInfra
{
    static class Program
    {
        public static readonly string Pasta = Path.GetDirectoryName(Application.ExecutablePath);
        public static readonly string ArqConfig = Path.Combine(Pasta, "config.ini");
        public static readonly CultureInfo BR = new CultureInfo("pt-BR");

        [STAThread]
        static void Main(string[] args)
        {
            bool primeiro;
            using (var m = new Mutex(true, "Local\\AlertaInfra", out primeiro))
            {
                if (!primeiro)
                {
                    MessageBox.Show("O Alerta Infra já está aberto.\nO ícone fica ao lado do relógio.", "Alerta Infra");
                    return;
                }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;

                if (!File.Exists(ArqConfig))
                {
                    MessageBox.Show("Não achei o config.ini em:\n" + Pasta, "Alerta Infra", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return;
                }
                Application.Run(new App(args.Contains("/instalado")));
            }
        }

        public static void Log(string msg)
        {
            try
            {
                string arq = Path.Combine(Pasta, "alerta.log");
                if (File.Exists(arq) && new FileInfo(arq).Length > 1024 * 1024)
                {
                    File.Copy(arq, arq + ".antigo", true);
                    File.Delete(arq);
                }
                File.AppendAllText(arq, DateTime.Now.ToString("dd/MM/yyyy HH:mm:ss") + "  " + msg.Replace("\n", " | ") + Environment.NewLine, Encoding.UTF8);
            }
            catch { }
        }

        public static string Duracao(TimeSpan t)
        {
            if (t.TotalMinutes < 1) return "menos de 1 min";
            if (t.TotalHours < 1) return (int)t.TotalMinutes + " min";
            if (t.TotalDays < 1) return (int)t.TotalHours + " h " + t.Minutes + " min";
            return (int)t.TotalDays + " d " + t.Hours + " h";
        }

        public static string Corta(string s, int max)
        {
            if (s == null) return "";
            return s.Length <= max ? s : s.Substring(0, max - 1) + "…";
        }

        // "*🔴 RACK - 10.0.0.2 FORA*" e "🔴 RACK - 10.0.0.2 FORA" viram a mesma chave
        public static string Chave(string s)
        {
            var sb = new StringBuilder();
            bool espaco = false;
            foreach (char c in (s ?? "").Normalize(NormalizationForm.FormD))
            {
                if (CharUnicodeInfo.GetUnicodeCategory(c) == UnicodeCategory.NonSpacingMark) continue;
                if (char.IsLetterOrDigit(c))
                {
                    if (espaco && sb.Length > 0) sb.Append(' ');
                    sb.Append(char.ToLowerInvariant(c));
                    espaco = false;
                }
                else if (char.IsWhiteSpace(c) || c == '-') espaco = true;
            }
            return sb.ToString();
        }
    }

    // ------------------------------------------------------------------ config.ini
    class Config
    {
        public string ZabbixUrl = "", ZabbixToken = "", TempUrl = "", EvoUrl = "", EvoManager = "";
        public List<string> Grupos = new List<string>();
        public List<string> Filtros = new List<string>();
        public int SeveridadeMin = 0, Intervalo = 30, AtrasoMaxMin = 5, LembreteMin = 30, EsperaZapMin = 3;
        public bool Som = true, MostrarMensagens = true;

        public string ZabbixWeb
        {
            get
            {
                int i = ZabbixUrl.LastIndexOf("api_jsonrpc.php", StringComparison.OrdinalIgnoreCase);
                return i > 0 ? ZabbixUrl.Substring(0, i) : ZabbixUrl;
            }
        }

        static List<string> Lista(string v)
        {
            return v.Split(';').Select(s => s.Trim()).Where(s => s != "").ToList();
        }

        public static Config Carregar(string arq)
        {
            var c = new Config();
            foreach (string bruta in File.ReadAllLines(arq, Encoding.UTF8))
            {
                string linha = bruta.Trim();
                if (linha == "" || linha.StartsWith("#") || linha.StartsWith(";") || linha.StartsWith("[")) continue;
                int i = linha.IndexOf('=');
                if (i < 0) continue;
                string k = linha.Substring(0, i).Trim().ToLowerInvariant();
                string v = linha.Substring(i + 1).Trim();
                switch (k)
                {
                    case "zabbix_url": c.ZabbixUrl = v; break;
                    case "zabbix_token": c.ZabbixToken = v; break;
                    case "grupos": c.Grupos = Lista(v); break;
                    case "filtro": c.Filtros = Lista(v); break;
                    case "severidade_minima": int.TryParse(v, out c.SeveridadeMin); break;
                    case "temperatura_url": c.TempUrl = v; break;
                    case "evolution_url": c.EvoUrl = v; break;
                    case "evolution_manager": c.EvoManager = v; break;
                    case "mostrar_mensagens": c.MostrarMensagens = v != "0"; break;
                    case "espera_whatsapp_min": int.TryParse(v, out c.EsperaZapMin); break;
                    case "atraso_max":
                    case "temperatura_atraso_max": int.TryParse(v, out c.AtrasoMaxMin); break;
                    case "lembrete_min": int.TryParse(v, out c.LembreteMin); break;
                    case "intervalo": int.TryParse(v, out c.Intervalo); break;
                    case "som": c.Som = v != "0"; break;
                }
            }
            if (c.Intervalo < 10) c.Intervalo = 10;
            if (c.AtrasoMaxMin < 2) c.AtrasoMaxMin = 2;
            if (c.EsperaZapMin < 1) c.EsperaZapMin = 1;
            if (c.EvoUrl == "") c.MostrarMensagens = false;
            if (c.EvoManager == "" && c.EvoUrl != "")
            {
                try { c.EvoManager = "http://" + new Uri(c.EvoUrl).Host + ":8090/manager"; } catch { }
            }
            return c;
        }
    }

    // ------------------------------------------------------------------ HTTP
    class Web : WebClient
    {
        protected override WebRequest GetWebRequest(Uri uri)
        {
            var r = base.GetWebRequest(uri);
            r.Timeout = 15000;
            return r;
        }

        public static Dictionary<string, object> BaixarJson(string url)
        {
            using (var w = new Web())
            {
                w.Encoding = Encoding.UTF8;
                w.Headers[HttpRequestHeader.CacheControl] = "no-cache";
                return new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.Deserialize<Dictionary<string, object>>(w.DownloadString(url));
            }
        }
    }

    class ZabbixErro : Exception
    {
        public ZabbixErro(string m) : base(m) { }
    }

    // API do Zabbix. Tenta o token no cabecalho (Zabbix 6.4+); se der erro,
    // manda no campo "auth" (Zabbix 5.4 a 6.2) e guarda qual funcionou.
    class Zabbix
    {
        readonly string url, token;
        bool modoDefinido = false, authNoCorpo = false;
        int id = 1;
        readonly JavaScriptSerializer js = new JavaScriptSerializer { MaxJsonLength = int.MaxValue };

        public Zabbix(string url, string token)
        {
            this.url = url;
            this.token = token;
        }

        public object Chamar(string metodo, object parametros)
        {
            if (modoDefinido) return Enviar(metodo, parametros, authNoCorpo);
            try
            {
                object r = Enviar(metodo, parametros, false);
                modoDefinido = true;
                return r;
            }
            catch (ZabbixErro primeiro)
            {
                try
                {
                    object r = Enviar(metodo, parametros, true);
                    modoDefinido = true;
                    authNoCorpo = true;
                    return r;
                }
                catch (ZabbixErro) { throw primeiro; }
            }
        }

        object Enviar(string metodo, object parametros, bool noCorpo)
        {
            var req = new Dictionary<string, object>();
            req["jsonrpc"] = "2.0";
            req["method"] = metodo;
            req["params"] = parametros;
            req["id"] = id++;
            if (noCorpo) req["auth"] = token;

            using (var w = new Web())
            {
                w.Encoding = Encoding.UTF8;
                w.Headers[HttpRequestHeader.ContentType] = "application/json-rpc";
                if (!noCorpo) w.Headers[HttpRequestHeader.Authorization] = "Bearer " + token;
                string resp = w.UploadString(url, "POST", js.Serialize(req));
                Dictionary<string, object> d;
                try { d = js.Deserialize<Dictionary<string, object>>(resp); }
                catch { throw new Exception("Resposta estranha do Zabbix. Confira o zabbix_url (tem que terminar em api_jsonrpc.php)."); }
                if (d.ContainsKey("error"))
                {
                    var e = d["error"] as Dictionary<string, object>;
                    string msg = "erro";
                    if (e != null)
                        msg = (Convert.ToString(e["message"]) + " " + (e.ContainsKey("data") ? Convert.ToString(e["data"]) : "")).Trim();
                    throw new ZabbixErro(msg);
                }
                return d["result"];
            }
        }
    }

    // ------------------------------------------------------------------ dados
    class Problema
    {
        public string Id, Host, Nome;
        public int Sev;
        public DateTime Desde;

        public static readonly string[] Severidades = { "Não classificada", "Informação", "Atenção", "Média", "Alta", "Desastre" };
        public string SevNome { get { return Sev >= 0 && Sev < Severidades.Length ? Severidades[Sev] : Sev.ToString(); } }
    }

    class ResZabbix
    {
        public Dictionary<string, Problema> Lista;
    }

    class Temp
    {
        public bool Ok, Alta, Alag, Gas, SemLeitura;
        public double? T, U, Limite;
        public long Atualizado;

        public string TempTxt { get { return T.HasValue ? T.Value.ToString("0.0", Program.BR) + " °C" : "sem leitura"; } }
        public string LimiteTxt { get { return Limite.HasValue ? Limite.Value.ToString("0.0", Program.BR) + " °C" : "?"; } }
    }

    class Mensagem
    {
        public string Id, Texto;
        public long Ts;
    }

    class Evo
    {
        public long Atualizado;
        public string Estado, Erro;
        public List<Mensagem> Mensagens = new List<Mensagem>();
    }

    class Resultado<T> where T : class
    {
        public T Dado;
        public string Erro;
    }

    class Aviso
    {
        public string Titulo, Texto, Chave;
        public ToolTipIcon Icone;
        public bool Grave, Espelho;
        public DateTime Ate;
    }

    // O servidor grava o arquivo de status a cada minuto. Se o carimbo parar de mudar, o servico parou.
    class Carimbo
    {
        long ultimo = -1;
        DateTime mudouEm = DateTime.Now;

        public bool Parado(long atual, int minutos)
        {
            if (atual != ultimo)
            {
                ultimo = atual;
                mudouEm = DateTime.Now;
            }
            return (DateTime.Now - mudouEm).TotalMinutes > minutos;
        }

        public DateTime MudouEm { get { return mudouEm; } }
    }

    // ------------------------------------------------------------------ programa
    class App : ApplicationContext
    {
        Config cfg;
        Config cfgNova;
        Zabbix zbx;
        List<string> grupoIds;

        readonly NotifyIcon icone = new NotifyIcon();
        readonly Control ui = new Control();
        readonly System.Windows.Forms.Timer timerConsulta = new System.Windows.Forms.Timer();
        readonly System.Windows.Forms.Timer timerAvisos = new System.Windows.Forms.Timer();
        readonly Queue<Aviso> fila = new Queue<Aviso>();
        DateTime ultimoBalao = DateTime.MinValue;
        bool consultando = false;
        readonly Icon icVerde, icVermelho, icAmarelo;

        // Zabbix
        public Dictionary<string, Problema> Ativos;     // null = ainda nao consultou
        public string ErroZabbix;
        public DateTime UltimaZabbix;
        int falhasZabbix = 0;
        bool avisouZabbix = false;

        // temperatura
        public Temp TempAtual;
        Temp ultimaBoa;
        public string ErroTemp;
        readonly Carimbo carimboTemp = new Carimbo();
        int falhasTemp = 0;
        bool avisouTemp = false;
        DateTime ultimoLembrete = DateTime.MinValue;

        // Evolution
        public Evo EvoAtual;
        public string ErroEvo;
        readonly Carimbo carimboEvo = new Carimbo();
        int falhasEvo = 0, evoRuim = 0;
        bool avisouEvoDados = false, avisouZapOff = false, mensagensIniciadas = false;
        readonly HashSet<string> vistas = new HashSet<string>();
        public int MensagensRecebidas = 0;

        // Para nao avisar duas vezes a mesma coisa (detectado aqui + mensagem do WhatsApp)
        readonly List<Aviso> pendentes = new List<Aviso>();
        readonly Dictionary<string, DateTime> zapRecentes = new Dictionary<string, DateTime>();
        readonly Dictionary<string, DateTime> diretosRecentes = new Dictionary<string, DateTime>();

        public DateTime SilenciarAte = DateTime.MinValue;
        public readonly List<string> Historico = new List<string>();
        StatusForm janela;
        ToolStripMenuItem miSilenciar, miIniciar, miZabbix, miEvo;

        public Config Cfg { get { return cfg; } }

        public App(bool instalado)
        {
            ui.CreateControl();
            icVerde = Bolinha(Color.FromArgb(40, 170, 70));
            icVermelho = Bolinha(Color.FromArgb(220, 40, 40));
            icAmarelo = Bolinha(Color.FromArgb(235, 170, 20));

            cfg = Config.Carregar(Program.ArqConfig);
            zbx = NovoZabbix(cfg);

            var menu = new ContextMenuStrip();
            var miStatus = new ToolStripMenuItem("Ver status", null, delegate { AbrirJanela(); });
            miStatus.Font = new Font(miStatus.Font, FontStyle.Bold);
            menu.Items.Add(miStatus);
            miZabbix = new ToolStripMenuItem("Abrir o Zabbix", null, delegate { Abrir(cfg.ZabbixWeb); });
            menu.Items.Add(miZabbix);
            miEvo = new ToolStripMenuItem("Abrir a Evolution (QR Code)", null, delegate { Abrir(cfg.EvoManager); });
            menu.Items.Add(miEvo);
            menu.Items.Add(new ToolStripSeparator());
            miSilenciar = new ToolStripMenuItem("Silenciar por 1 hora", null, delegate
            {
                SilenciarAte = Silenciado ? DateTime.MinValue : DateTime.Now.AddHours(1);
                Program.Log(Silenciado ? "Silenciado até " + SilenciarAte.ToString("HH:mm") : "Avisos ligados de novo");
                AtualizarTela();
            });
            menu.Items.Add(miSilenciar);
            miIniciar = new ToolStripMenuItem("Iniciar com o Windows", null, delegate { IniciarComWindows(!miIniciar.Checked); });
            menu.Items.Add(miIniciar);
            menu.Items.Add(new ToolStripMenuItem("Editar configuração", null, delegate { Abrir("notepad.exe", Program.ArqConfig); }));
            menu.Items.Add(new ToolStripMenuItem("Recarregar configuração", null, delegate
            {
                try { cfgNova = Config.Carregar(Program.ArqConfig); Consultar(); }
                catch (Exception ex) { MessageBox.Show("Erro no config.ini: " + ex.Message, "Alerta Infra"); }
            }));
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(new ToolStripMenuItem("Sair", null, delegate { Sair(); }));
            menu.Opening += delegate
            {
                miSilenciar.Text = Silenciado ? "Voltar a avisar (silenciado até " + SilenciarAte.ToString("HH:mm") + ")" : "Silenciar por 1 hora";
                miIniciar.Checked = IniciaComWindows();
                miZabbix.Visible = cfg.ZabbixUrl != "";
                miEvo.Visible = cfg.EvoManager != "";
            };

            icone.ContextMenuStrip = menu;
            icone.Icon = icAmarelo;
            icone.Text = "Alerta Infra: consultando...";
            icone.Visible = true;
            icone.DoubleClick += delegate { AbrirJanela(); };
            icone.BalloonTipClicked += delegate { AbrirJanela(); };

            timerAvisos.Interval = 1000;
            timerAvisos.Tick += delegate { VerificarPendentes(); MostrarProximoAviso(); };
            timerAvisos.Start();

            timerConsulta.Interval = cfg.Intervalo * 1000;
            timerConsulta.Tick += delegate { Consultar(); };
            timerConsulta.Start();

            Program.Log("Iniciado");
            if (instalado)
                Enfileirar("Alerta Infra instalado", "Ele fica aqui perto do relógio. Clique duas vezes no ícone para ver o status.", ToolTipIcon.Info, false, false);

            if ((cfg.ZabbixUrl != "" && cfg.ZabbixToken == "") || (cfg.ZabbixUrl == "" && cfg.TempUrl == "" && cfg.EvoUrl == ""))
            {
                MessageBox.Show("Falta preencher o config.ini (endereço e token do Zabbix, temperatura e/ou Evolution).\n\n" +
                                "Depois de salvar, clique com o botão direito no ícone > Recarregar configuração.",
                                "Alerta Infra", MessageBoxButtons.OK, MessageBoxIcon.Information);
                Abrir("notepad.exe", Program.ArqConfig);
            }

            Consultar();
        }

        static Zabbix NovoZabbix(Config c)
        {
            return c.ZabbixUrl != "" && c.ZabbixToken != "" ? new Zabbix(c.ZabbixUrl, c.ZabbixToken) : null;
        }

        public bool Silenciado { get { return DateTime.Now < SilenciarAte; } }

        // WhatsApp funcionando e mostrando as mensagens aqui: os avisos detectados pelo
        // programa esperam um pouco pela mensagem do WhatsApp para nao aparecer repetido.
        public bool WhatsAppOk
        {
            get { return cfg.EvoUrl != "" && EvoAtual != null && ErroEvo == null && EvoAtual.Estado == "open"; }
        }

        // ---------------------------------------------------------- consulta
        void Consultar()
        {
            if (consultando) return;
            if (cfgNova != null)
            {
                cfg = cfgNova;
                cfgNova = null;
                zbx = NovoZabbix(cfg);
                grupoIds = null;
                Ativos = null;
                ErroZabbix = null;
                timerConsulta.Interval = cfg.Intervalo * 1000;
                Program.Log("Configuração recarregada");
            }
            consultando = true;
            ThreadPool.QueueUserWorkItem(delegate
            {
                Resultado<ResZabbix> rz = Coletar(ColetarZabbix);
                Resultado<Temp> rt = Coletar(ColetarTemp);
                Resultado<Evo> re = Coletar(ColetarEvo);
                ui.BeginInvoke(new Action(delegate
                {
                    try
                    {
                        AplicarEvo(re);      // primeiro: as mensagens que chegaram evitam aviso repetido
                        AplicarZabbix(rz);
                        AplicarTemp(rt);
                        AtualizarTela();
                    }
                    catch (Exception ex) { Program.Log("ERRO interno: " + ex); }
                    finally { consultando = false; }
                }));
            });
        }

        static Resultado<T> Coletar<T>(Func<Resultado<T>> f) where T : class
        {
            try { return f(); }
            catch (Exception ex) { return new Resultado<T> { Erro = ex.Message }; }
        }

        Resultado<ResZabbix> ColetarZabbix()
        {
            if (cfg.ZabbixUrl == "") return null;
            if (zbx == null) return new Resultado<ResZabbix> { Erro = "Falta o zabbix_token no config.ini" };

            if (grupoIds == null && cfg.Grupos.Count > 0)
            {
                var pg = new Dictionary<string, object>();
                pg["output"] = new[] { "groupid", "name" };
                pg["filter"] = new Dictionary<string, object> { { "name", cfg.Grupos } };
                var ids = new List<string>();
                var nomes = new List<string>();
                foreach (Dictionary<string, object> g in (IEnumerable)zbx.Chamar("hostgroup.get", pg))
                {
                    ids.Add(Convert.ToString(g["groupid"]));
                    nomes.Add(Convert.ToString(g["name"]));
                }
                var faltando = cfg.Grupos.Where(n => !nomes.Contains(n)).ToList();
                if (ids.Count == 0)
                    return new Resultado<ResZabbix> { Erro = "Nenhum grupo encontrado no Zabbix: " + string.Join(", ", cfg.Grupos) };
                if (faltando.Count > 0) Program.Log("Grupo não encontrado no Zabbix (ignorado): " + string.Join(", ", faltando));
                grupoIds = ids;
            }

            var p = new Dictionary<string, object>();
            p["output"] = new[] { "triggerid", "description", "priority", "lastchange" };
            p["filter"] = new Dictionary<string, object> { { "value", 1 } };
            p["monitored"] = true;
            p["skipDependent"] = true;      // respeita as dependencias: switch de baixo nao avisa se o de cima caiu
            p["expandDescription"] = true;
            p["selectHosts"] = new[] { "name", "maintenance_status" };
            if (cfg.SeveridadeMin > 0) p["min_severity"] = cfg.SeveridadeMin;
            if (grupoIds != null) p["groupids"] = grupoIds;
            if (cfg.Filtros.Count > 0)
            {
                p["search"] = new Dictionary<string, object> { { "description", cfg.Filtros } };
                p["searchByAny"] = true;
            }

            var lista = new Dictionary<string, Problema>();
            foreach (Dictionary<string, object> t in (IEnumerable)zbx.Chamar("trigger.get", p))
            {
                string host = "?";
                bool manutencao = false;
                var hosts = t.ContainsKey("hosts") ? t["hosts"] as ArrayList : null;
                if (hosts != null && hosts.Count > 0)
                {
                    var h = (Dictionary<string, object>)hosts[0];
                    host = Convert.ToString(h["name"]);
                    manutencao = h.ContainsKey("maintenance_status") && Convert.ToString(h["maintenance_status"]) == "1";
                }
                if (manutencao) continue;   // host em manutencao programada no Zabbix: nao avisa

                var pr = new Problema
                {
                    Id = Convert.ToString(t["triggerid"]),
                    Host = host,
                    Nome = Convert.ToString(t["description"]),
                    Sev = int.Parse(Convert.ToString(t["priority"])),
                    Desde = DateTimeOffset.FromUnixTimeSeconds(long.Parse(Convert.ToString(t["lastchange"]))).LocalDateTime
                };
                lista[pr.Id] = pr;
            }
            return new Resultado<ResZabbix> { Dado = new ResZabbix { Lista = lista } };
        }

        Resultado<Temp> ColetarTemp()
        {
            if (cfg.TempUrl == "") return null;
            var d = Web.BaixarJson(cfg.TempUrl);
            return new Resultado<Temp>
            {
                Dado = new Temp
                {
                    Ok = Bool(d, "leitura_ok"),
                    T = Num(d, "temp"),
                    U = Num(d, "umid"),
                    Limite = Num(d, "limite"),
                    Alta = Bool(d, "temp_alta"),
                    Alag = Bool(d, "alagamento"),
                    Gas = Bool(d, "gas"),
                    SemLeitura = Bool(d, "sem_leitura"),
                    Atualizado = d.ContainsKey("atualizado") ? Convert.ToInt64(d["atualizado"]) : 0
                }
            };
        }

        Resultado<Evo> ColetarEvo()
        {
            if (cfg.EvoUrl == "") return null;
            var d = Web.BaixarJson(cfg.EvoUrl);
            var e = new Evo
            {
                Atualizado = d.ContainsKey("atualizado") ? Convert.ToInt64(d["atualizado"]) : 0,
                Estado = d.ContainsKey("estado") ? Convert.ToString(d["estado"]) : "desconhecido",
                Erro = d.ContainsKey("erro") && d["erro"] != null ? Convert.ToString(d["erro"]) : null
            };
            var msgs = d.ContainsKey("mensagens") ? d["mensagens"] as ArrayList : null;
            if (msgs != null)
                foreach (Dictionary<string, object> m in msgs)
                    e.Mensagens.Add(new Mensagem
                    {
                        Id = Convert.ToString(m["id"]),
                        Texto = Convert.ToString(m["texto"]),
                        Ts = m.ContainsKey("ts") ? Convert.ToInt64(m["ts"]) : 0
                    });
            return new Resultado<Evo> { Dado = e };
        }

        static double? Num(Dictionary<string, object> d, string k)
        {
            if (!d.ContainsKey(k) || d[k] == null) return null;
            return Convert.ToDouble(d[k], CultureInfo.InvariantCulture);
        }

        static bool Bool(Dictionary<string, object> d, string k)
        {
            if (!d.ContainsKey(k) || d[k] == null) return false;
            if (d[k] is bool) return (bool)d[k];
            return Convert.ToString(d[k], CultureInfo.InvariantCulture) == "1";
        }

        // ---------------------------------------------------------- regras: Evolution
        void AplicarEvo(Resultado<Evo> r)
        {
            if (r == null) return;
            if (r.Erro != null)
            {
                ErroEvo = "Não consegui ler o status da Evolution: " + r.Erro;
                falhasEvo++;
                Program.Log("Evolution: " + r.Erro);
                if (falhasEvo >= 2 && !avisouEvoDados)
                {
                    avisouEvoDados = true;
                    Enfileirar("⚠️ Sem dados da Evolution", "O serviço evo-painel do servidor não respondeu.\n" + r.Erro, ToolTipIcon.Warning, false, false);
                }
                LiberarPendentes();
                return;
            }
            falhasEvo = 0;
            var n = r.Dado;

            if (carimboEvo.Parado(n.Atualizado, cfg.AtrasoMaxMin))
            {
                ErroEvo = "O servidor não atualiza o status da Evolution desde " + carimboEvo.MudouEm.ToString("HH:mm");
                EvoAtual = n;
                if (!avisouEvoDados)
                {
                    avisouEvoDados = true;
                    Enfileirar("⚠️ Sem dados da Evolution", ErroEvo + ".\nVeja se o evo-painel está rodando no servidor.", ToolTipIcon.Warning, false, false);
                }
                LiberarPendentes();
                return;
            }
            if (avisouEvoDados) Enfileirar("🟢 Dados da Evolution voltaram", "WhatsApp: " + EstadoTxt(n.Estado), ToolTipIcon.Info, false, false);
            avisouEvoDados = false;
            ErroEvo = null;
            EvoAtual = n;

            // Conexao do WhatsApp (2 consultas seguidas ruins antes de avisar, para nao avisar oscilacao)
            if (n.Estado == "open")
            {
                evoRuim = 0;
                if (avisouZapOff) Enfileirar("🟢 WhatsApp conectado de novo", "Os alertas voltaram a chegar no grupo.", ToolTipIcon.Info, false, false);
                avisouZapOff = false;
            }
            else
            {
                evoRuim++;
                if (evoRuim >= 2 && !avisouZapOff)
                {
                    avisouZapOff = true;
                    Enfileirar("⚠️ WhatsApp desconectado", ExplicaEstado(n), ToolTipIcon.Warning, true, false);
                }
            }

            // Mensagens que a Evolution mandou nos grupos
            if (cfg.MostrarMensagens)
            {
                if (!mensagensIniciadas)
                {
                    foreach (var m in n.Mensagens) vistas.Add(m.Id);     // as antigas nao viram aviso
                    mensagensIniciadas = true;
                }
                else
                {
                    foreach (var m in n.Mensagens.OrderBy(x => x.Ts))
                        if (vistas.Add(m.Id)) ChegouMensagem(m);
                }
                if (vistas.Count > 2000)
                {
                    vistas.Clear();
                    foreach (var m in n.Mensagens) vistas.Add(m.Id);
                }
            }

            if (!WhatsAppOk) LiberarPendentes();
        }

        static string EstadoTxt(string e)
        {
            switch (e)
            {
                case "open": return "conectado";
                case "close": return "desconectado";
                case "connecting": return "reconectando";
                case "fora": return "Evolution fora do ar";
                case "erro": return "erro na Evolution";
                default: return e;
            }
        }

        string ExplicaEstado(Evo n)
        {
            switch (n.Estado)
            {
                case "close":
                    return "Os alertas NÃO estão chegando no grupo.\nLeia o QR Code de novo em " + cfg.EvoManager;
                case "connecting":
                    return "A Evolution está tentando reconectar. Se não voltar, leia o QR Code de novo em " + cfg.EvoManager;
                case "fora":
                    return "A Evolution não responde no servidor (container parado?).";
                case "erro":
                    return "A Evolution respondeu com erro (" + n.Erro + "). Confira o nome da instância.";
                default:
                    return "Estado: " + n.Estado;
            }
        }

        void ChegouMensagem(Mensagem m)
        {
            MensagensRecebidas++;
            var linhas = m.Texto.Replace("\r", "").Split('\n').Select(l => l.Trim()).Where(l => l != "").ToList();
            if (linhas.Count == 0) return;
            string titulo = linhas[0].Trim('*', ' ');
            string corpo = string.Join("\n", linhas.Skip(1).Select(l => l.Trim('*')));
            string ch = Program.Chave(titulo);
            zapRecentes[ch] = DateTime.Now;

            bool grave = titulo.StartsWith("🔴") || titulo.StartsWith("🚨") || titulo.StartsWith("⚠");
            var a = new Aviso
            {
                Titulo = titulo,
                Texto = corpo,
                Icone = titulo.StartsWith("⚠") ? ToolTipIcon.Warning : grave ? ToolTipIcon.Error : ToolTipIcon.Info,
                Grave = grave
            };

            var pend = pendentes.FirstOrDefault(x => x.Chave == ch);
            if (pend != null)
            {
                pendentes.Remove(pend);         // ja estava no historico; mostra a versao do WhatsApp
                Program.Log("WHATSAPP " + titulo + " (mesmo aviso já detectado aqui)");
                MostrarLote(new List<Aviso> { a });
                return;
            }
            if (Recente(diretosRecentes, ch))
            {
                Program.Log("WHATSAPP " + titulo + " (já avisado antes)");
                return;
            }
            Program.Log("WHATSAPP " + titulo + (corpo != "" ? " | " + corpo : ""));
            AddHistorico("WhatsApp: " + titulo, corpo);
            MostrarLote(new List<Aviso> { a });
        }

        // ---------------------------------------------------------- regras: Zabbix
        void AplicarZabbix(Resultado<ResZabbix> r)
        {
            if (r == null) return;
            if (r.Erro != null)
            {
                ErroZabbix = r.Erro;
                falhasZabbix++;
                Program.Log("Zabbix: " + r.Erro);
                if (falhasZabbix >= 2 && !avisouZabbix)
                {
                    avisouZabbix = true;
                    Enfileirar("⚠️ Sem conexão com o Zabbix", r.Erro, ToolTipIcon.Warning, false, false);
                }
                return;
            }

            if (avisouZabbix) Enfileirar("🟢 Conexão com o Zabbix voltou", "Avisos de queda funcionando de novo.", ToolTipIcon.Info, false, false);
            avisouZabbix = false;
            falhasZabbix = 0;
            ErroZabbix = null;
            UltimaZabbix = DateTime.Now;

            var lista = r.Dado.Lista;
            bool primeira = Ativos == null;
            var antes = Ativos ?? new Dictionary<string, Problema>();
            var novos = lista.Values.Where(p => !antes.ContainsKey(p.Id)).OrderBy(p => p.Desde).ToList();
            var voltaram = antes.Values.Where(p => !lista.ContainsKey(p.Id)).OrderBy(p => p.Host).ToList();
            Ativos = lista;

            if (primeira)
            {
                if (novos.Count > 0)
                    Enfileirar("🔴 " + novos.Count + " fora agora",
                               string.Join("\n", novos.Select(p => p.Host + " (desde " + p.Desde.ToString("dd/MM HH:mm") + ")")),
                               ToolTipIcon.Error, true, false);
                return;
            }

            // Mesmo titulo da mensagem do WhatsApp (media type do Zabbix): assim da para reconhecer repetido
            var lote = new List<Aviso>();
            foreach (var p in novos)
                lote.Add(new Aviso
                {
                    Titulo = "🔴 " + p.Host + " FORA",
                    Texto = p.Nome + "\nSeveridade: " + p.SevNome + "\nDesde " + p.Desde.ToString("HH:mm"),
                    Icone = ToolTipIcon.Error, Grave = true, Espelho = true
                });
            foreach (var p in voltaram)
                lote.Add(new Aviso
                {
                    Titulo = "🟢 " + p.Host + " VOLTOU",
                    Texto = "Ficou fora por " + Program.Duracao(DateTime.Now - p.Desde),
                    Icone = ToolTipIcon.Info, Espelho = true
                });
            Processar(lote);
        }

        // ---------------------------------------------------------- regras: temperatura
        void AplicarTemp(Resultado<Temp> r)
        {
            if (r == null) return;
            if (r.Erro != null)
            {
                ErroTemp = "Não consegui ler o status: " + r.Erro;
                falhasTemp++;
                Program.Log("Temperatura: " + r.Erro);
                if (falhasTemp >= 2 && !avisouTemp)
                {
                    avisouTemp = true;
                    Enfileirar("⚠️ Sem dados da temperatura", "Não consegui falar com o servidor da temperatura.\n" + r.Erro, ToolTipIcon.Warning, false, false);
                }
                return;
            }
            falhasTemp = 0;
            var n = r.Dado;

            if (carimboTemp.Parado(n.Atualizado, cfg.AtrasoMaxMin))
            {
                ErroTemp = "O servidor não atualiza a temperatura desde " + carimboTemp.MudouEm.ToString("HH:mm");
                TempAtual = n;
                if (!avisouTemp)
                {
                    avisouTemp = true;
                    Enfileirar("⚠️ Sem dados da temperatura", ErroTemp + ".\nVeja se o temp-alerta está rodando no servidor.", ToolTipIcon.Warning, false, false);
                }
                return;
            }

            if (avisouTemp) Enfileirar("🟢 Dados da temperatura voltaram", "Agora: " + n.TempTxt, ToolTipIcon.Info, false, false);
            avisouTemp = false;
            ErroTemp = null;

            var a = TempAtual;
            TempAtual = n;
            var lote = new List<Aviso>();

            // Os titulos sao os mesmos que o temp-alerta.sh manda no WhatsApp
            if (n.SemLeitura && (a == null || !a.SemLeitura))
                lote.Add(Av("⚠️ Sem leitura do sensor do data center", "O servidor não consegue ler o HIT.", ToolTipIcon.Warning, true));
            else if (!n.SemLeitura && a != null && a.SemLeitura)
                lote.Add(Av("🟢 Leitura do sensor voltou", "Temperatura: " + n.TempTxt, ToolTipIcon.Info, false));

            if (n.Ok)
            {
                var b = ultimaBoa;
                ultimaBoa = n;
                string tl = "Temperatura: " + n.TempTxt + "\nLimite: " + n.LimiteTxt;

                if (n.Alta && (b == null || !b.Alta))
                {
                    ultimoLembrete = DateTime.Now;
                    lote.Add(Av("🔴 Temperatura ALTA no data center", tl, ToolTipIcon.Error, true));
                }
                else if (n.Alta && cfg.LembreteMin > 0 && (DateTime.Now - ultimoLembrete).TotalMinutes >= cfg.LembreteMin)
                {
                    ultimoLembrete = DateTime.Now;
                    // com o WhatsApp funcionando, o lembrete vem pela mensagem do grupo
                    if (!(cfg.MostrarMensagens && WhatsAppOk))
                        lote.Add(Av("🔴 Temperatura continua ALTA", tl, ToolTipIcon.Error, true));
                }
                else if (!n.Alta && b != null && b.Alta)
                    lote.Add(Av("🟢 Temperatura normalizada", "Temperatura: " + n.TempTxt, ToolTipIcon.Info, false));

                if (n.Alag && (b == null || !b.Alag))
                    lote.Add(Av("🚨 ALAGAMENTO detectado no data center", "O sensor do HIT detectou água.", ToolTipIcon.Error, true));
                else if (!n.Alag && b != null && b.Alag)
                    lote.Add(Av("🟢 Alagamento normalizado", "", ToolTipIcon.Info, false));

                if (n.Gas && (b == null || !b.Gas))
                    lote.Add(Av("🚨 GAS detectado no data center", "O sensor do HIT detectou gás.", ToolTipIcon.Error, true));
                else if (!n.Gas && b != null && b.Gas)
                    lote.Add(Av("🟢 Gas normalizado", "", ToolTipIcon.Info, false));
            }
            Processar(lote);
        }

        static Aviso Av(string titulo, string texto, ToolTipIcon ic, bool grave)
        {
            return new Aviso { Titulo = titulo, Texto = texto, Icone = ic, Grave = grave, Espelho = true };
        }

        public bool TemAlarme
        {
            get
            {
                bool zb = Ativos != null && Ativos.Count > 0;
                bool tp = TempAtual != null && ErroTemp == null &&
                          (TempAtual.SemLeitura || (ultimaBoa != null && (ultimaBoa.Alta || ultimaBoa.Alag || ultimaBoa.Gas)));
                return zb || tp;
            }
        }

        public bool TemFalhaConexao
        {
            get
            {
                return (ErroZabbix != null && falhasZabbix >= 2) || (ErroTemp != null && avisouTemp) ||
                       avisouEvoDados || avisouZapOff;
            }
        }

        // ---------------------------------------------------------- avisos
        void Enfileirar(string titulo, string texto, ToolTipIcon ic, bool grave, bool espelho)
        {
            Processar(new List<Aviso> { new Aviso { Titulo = titulo, Texto = texto, Icone = ic, Grave = grave, Espelho = espelho } });
        }

        // Espelho = aviso que tambem chega pelo WhatsApp. Com as mensagens ligadas e o WhatsApp
        // funcionando, ele espera alguns minutos: se a mensagem chegar, mostra so ela.
        void Processar(List<Aviso> lote)
        {
            var agora = new List<Aviso>();
            foreach (var a in lote)
            {
                Program.Log("AVISO " + a.Titulo + (a.Texto != "" ? " | " + a.Texto : ""));
                if (a.Espelho && cfg.MostrarMensagens)
                {
                    a.Chave = Program.Chave(a.Titulo);
                    if (Recente(zapRecentes, a.Chave))
                    {
                        Program.Log("   já tinha chegado pelo WhatsApp");
                        continue;       // o historico ja tem a mensagem do WhatsApp
                    }
                }
                AddHistorico(a.Titulo, a.Texto);
                if (a.Espelho && cfg.MostrarMensagens)
                {
                    diretosRecentes[a.Chave] = DateTime.Now;
                    if (WhatsAppOk)
                    {
                        a.Ate = DateTime.Now.AddMinutes(cfg.EsperaZapMin);
                        pendentes.Add(a);
                        continue;
                    }
                }
                agora.Add(a);
            }
            MostrarLote(agora);
        }

        void VerificarPendentes()
        {
            if (pendentes.Count == 0) return;
            var vencidos = pendentes.Where(p => DateTime.Now >= p.Ate).ToList();
            if (vencidos.Count == 0) return;
            foreach (var v in vencidos)
            {
                pendentes.Remove(v);
                Program.Log("   não chegou pelo WhatsApp em " + cfg.EsperaZapMin + " min, mostrando: " + v.Titulo);
            }
            MostrarLote(vencidos);
        }

        void LiberarPendentes()
        {
            if (pendentes.Count == 0) return;
            var todos = pendentes.ToList();
            pendentes.Clear();
            Program.Log("   WhatsApp com problema, mostrando " + todos.Count + " aviso(s) que esperavam");
            MostrarLote(todos);
        }

        static bool Recente(Dictionary<string, DateTime> d, string chave)
        {
            foreach (var k in d.Where(x => (DateTime.Now - x.Value).TotalMinutes > 15).Select(x => x.Key).ToList()) d.Remove(k);
            DateTime t;
            return d.TryGetValue(chave, out t);
        }

        void AddHistorico(string titulo, string texto)
        {
            Historico.Insert(0, DateTime.Now.ToString("dd/MM HH:mm") + "  " + titulo + (texto != "" ? "  —  " + texto.Replace("\n", " · ") : ""));
            if (Historico.Count > 300) Historico.RemoveAt(Historico.Count - 1);
        }

        // Mais de 3 de uma vez vira um aviso so, senao o Windows fica empilhando baloes
        void MostrarLote(List<Aviso> l)
        {
            if (l.Count == 0 || Silenciado) return;
            if (l.Count > 3)
            {
                bool erro = l.Any(x => x.Icone == ToolTipIcon.Error);
                fila.Enqueue(new Aviso
                {
                    Titulo = (erro ? "🔴 " : "") + l.Count + " avisos",
                    Texto = string.Join("\n", l.Select(x => x.Titulo)),
                    Icone = erro ? ToolTipIcon.Error : ToolTipIcon.Info,
                    Grave = l.Any(x => x.Grave)
                });
            }
            else
                foreach (var a in l) fila.Enqueue(a);
            MostrarProximoAviso();
        }

        // Um balao por vez, com intervalo, senao o Windows engole os anteriores
        void MostrarProximoAviso()
        {
            if (fila.Count == 0 || (DateTime.Now - ultimoBalao).TotalSeconds < 6) return;
            if (Silenciado) { fila.Clear(); return; }
            var a = fila.Dequeue();
            ultimoBalao = DateTime.Now;
            string texto = string.IsNullOrEmpty(a.Texto) ? " " : a.Texto;
            icone.ShowBalloonTip(10000, Program.Corta(a.Titulo, 63), Program.Corta(texto, 250), a.Icone);
            if (a.Grave && cfg.Som) SystemSounds.Hand.Play();
        }

        // ---------------------------------------------------------- tela
        void AtualizarTela()
        {
            Icon ic = TemAlarme ? icVermelho : (TemFalhaConexao || (Ativos == null && cfg.ZabbixUrl != "")) ? icAmarelo : icVerde;
            if (icone.Icon != ic) icone.Icon = ic;

            var partes = new List<string>();
            if (cfg.ZabbixUrl != "")
                partes.Add(ErroZabbix != null ? "Zabbix sem conexão" : Ativos == null ? "consultando" : Ativos.Count == 0 ? "tudo no ar" : Ativos.Count + " fora");
            if (cfg.TempUrl != "" && TempAtual != null && ErroTemp == null)
                partes.Add("DC " + TempAtual.TempTxt);
            if (cfg.EvoUrl != "")
                partes.Add(WhatsAppOk ? "Zap ok" : "Zap OFF");
            icone.Text = Program.Corta("Alerta Infra: " + string.Join(" | ", partes) + (Silenciado ? " (mudo)" : ""), 63);

            if (janela != null && !janela.IsDisposed) janela.Atualizar();
        }

        void AbrirJanela()
        {
            if (janela == null || janela.IsDisposed) janela = new StatusForm(this);
            janela.Atualizar();
            janela.Show();
            if (janela.WindowState == FormWindowState.Minimized) janela.WindowState = FormWindowState.Normal;
            janela.Activate();
        }

        public Icon IconeAtual { get { return icone.Icon; } }

        public string EvoStatusTxt
        {
            get
            {
                if (cfg.EvoUrl == "") return "WhatsApp: não configurado";
                if (ErroEvo != null) return "WhatsApp: " + ErroEvo;
                if (EvoAtual == null) return "WhatsApp: consultando...";
                return "WhatsApp: " + EstadoTxt(EvoAtual.Estado) +
                       (cfg.MostrarMensagens ? " · " + MensagensRecebidas + " mensagem(ns) dos grupos desde que abriu" : "");
            }
        }

        static void Abrir(string arquivo, string args = null)
        {
            try
            {
                if (args == null) Process.Start(arquivo);
                else Process.Start(arquivo, "\"" + args + "\"");
            }
            catch (Exception ex) { MessageBox.Show(ex.Message, "Alerta Infra"); }
        }

        const string ChaveRun = @"Software\Microsoft\Windows\CurrentVersion\Run";

        static bool IniciaComWindows()
        {
            using (var k = Registry.CurrentUser.OpenSubKey(ChaveRun))
                return k != null && k.GetValue("AlertaInfra") != null;
        }

        static void IniciarComWindows(bool sim)
        {
            using (var k = Registry.CurrentUser.CreateSubKey(ChaveRun))
            {
                if (sim) k.SetValue("AlertaInfra", "\"" + Application.ExecutablePath + "\"");
                else k.DeleteValue("AlertaInfra", false);
            }
        }

        void Sair()
        {
            Program.Log("Fechado pelo usuário");
            timerConsulta.Stop();
            timerAvisos.Stop();
            icone.Visible = false;
            icone.Dispose();
            ExitThread();
        }

        [DllImport("user32.dll")]
        static extern bool DestroyIcon(IntPtr h);

        static Icon Bolinha(Color cor)
        {
            using (var bmp = new Bitmap(32, 32))
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.Transparent);
                using (var b = new SolidBrush(cor)) g.FillEllipse(b, 3, 3, 26, 26);
                using (var p = new Pen(Color.FromArgb(120, 0, 0, 0), 2)) g.DrawEllipse(p, 3, 3, 26, 26);
                using (var brilho = new SolidBrush(Color.FromArgb(90, 255, 255, 255))) g.FillEllipse(brilho, 9, 7, 10, 7);
                IntPtr h = bmp.GetHicon();
                var ic = (Icon)Icon.FromHandle(h).Clone();
                DestroyIcon(h);
                return ic;
            }
        }
    }

    // ------------------------------------------------------------------ janela de status
    class StatusForm : Form
    {
        readonly App app;
        readonly Label lblTemp = new Label(), lblZbx = new Label(), lblEvo = new Label();
        readonly ListView lista = new ListView();
        readonly ListBox hist = new ListBox();

        public StatusForm(App app)
        {
            this.app = app;
            Text = "Alerta Infra";
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            Size = new Size(780, 540);
            MinimumSize = new Size(500, 350);
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Segoe UI", 9.5F);

            lista.View = View.Details;
            lista.FullRowSelect = true;
            lista.HeaderStyle = ColumnHeaderStyle.Nonclickable;
            lista.Dock = DockStyle.Fill;
            lista.Columns.Add("Host", 260);
            lista.Columns.Add("Problema", 200);
            lista.Columns.Add("Severidade", 90);
            lista.Columns.Add("Fora há", 110);

            hist.Dock = DockStyle.Fill;
            hist.IntegralHeight = false;
            hist.HorizontalScrollbar = true;

            var split = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Horizontal, SplitterDistance = 200 };
            split.Panel1.Controls.Add(lista);
            split.Panel1.Controls.Add(Titulo("Fora agora"));
            split.Panel2.Controls.Add(hist);
            split.Panel2.Controls.Add(Titulo("Histórico (desde que o programa abriu)"));

            lblTemp.Dock = DockStyle.Top;
            lblTemp.Height = 34;
            lblTemp.Font = new Font("Segoe UI", 12F, FontStyle.Bold);
            lblTemp.TextAlign = ContentAlignment.MiddleLeft;
            lblTemp.Padding = new Padding(6, 0, 0, 0);
            foreach (var l in new[] { lblZbx, lblEvo })
            {
                l.Dock = DockStyle.Top;
                l.Height = 24;
                l.TextAlign = ContentAlignment.MiddleLeft;
                l.Padding = new Padding(6, 0, 0, 0);
            }

            Controls.Add(split);
            Controls.Add(lblEvo);
            Controls.Add(lblZbx);
            Controls.Add(lblTemp);
        }

        static Label Titulo(string t)
        {
            return new Label
            {
                Text = t,
                Dock = DockStyle.Top,
                Height = 24,
                TextAlign = ContentAlignment.BottomLeft,
                Font = new Font("Segoe UI", 9.5F, FontStyle.Bold),
                Padding = new Padding(4, 0, 0, 2)
            };
        }

        public void Atualizar()
        {
            Icon = app.IconeAtual;
            var c = app.Cfg;

            if (c.TempUrl == "")
                lblTemp.Text = "Temperatura: não configurada";
            else if (app.TempAtual == null)
                lblTemp.Text = app.ErroTemp ?? "Temperatura: consultando...";
            else
            {
                var t = app.TempAtual;
                string txt = "Data center: " + t.TempTxt;
                if (t.U.HasValue) txt += "   ·   Umidade " + t.U.Value.ToString("0", Program.BR) + "%";
                txt += "   ·   Limite " + t.LimiteTxt;
                if (t.Ok && t.Alag) txt += "   ·   ALAGAMENTO";
                if (t.Ok && t.Gas) txt += "   ·   GÁS";
                if (app.ErroTemp != null) txt = "⚠ " + app.ErroTemp;
                lblTemp.Text = txt;
                lblTemp.ForeColor = app.ErroTemp != null ? Color.DarkGoldenrod : (t.Alta || t.Alag || t.Gas || t.SemLeitura) ? Color.Firebrick : Color.ForestGreen;
            }

            if (c.ZabbixUrl == "")
                lblZbx.Text = "Zabbix: não configurado";
            else if (app.ErroZabbix != null)
            {
                lblZbx.Text = "Zabbix: " + app.ErroZabbix;
                lblZbx.ForeColor = Color.DarkGoldenrod;
            }
            else if (app.Ativos == null)
                lblZbx.Text = "Zabbix: consultando...";
            else
            {
                lblZbx.Text = "Zabbix: conectado · última consulta " + app.UltimaZabbix.ToString("HH:mm:ss") +
                              (app.Silenciado ? " · avisos silenciados até " + app.SilenciarAte.ToString("HH:mm") : "");
                lblZbx.ForeColor = SystemColors.ControlText;
            }

            lblEvo.Text = app.EvoStatusTxt;
            lblEvo.ForeColor = c.EvoUrl == "" || app.EvoAtual == null ? SystemColors.ControlText : app.WhatsAppOk ? Color.ForestGreen : Color.DarkGoldenrod;

            lista.BeginUpdate();
            lista.Items.Clear();
            if (app.Ativos != null)
                foreach (var p in app.Ativos.Values.OrderByDescending(x => x.Sev).ThenBy(x => x.Desde))
                {
                    var it = new ListViewItem(new[] { p.Host, p.Nome, p.SevNome, Program.Duracao(DateTime.Now - p.Desde) });
                    if (p.Sev >= 4) it.ForeColor = Color.Firebrick;
                    lista.Items.Add(it);
                }
            lista.EndUpdate();

            hist.BeginUpdate();
            hist.Items.Clear();
            foreach (var h in app.Historico) hist.Items.Add(h);
            hist.EndUpdate();
        }
    }
}
