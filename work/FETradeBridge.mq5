//+------------------------------------------------------------------+
//| FETradeBridge.mq5                                                |
//| Bridge FE Trade <-> MT5 akun Exness Standard Cent (USC).        |
//| FE Trade (HP/web) -> Firebase Realtime Database -> EA ini -> MT5 |
//|                                                                  |
//| CARA PASANG:                                                     |
//| 1. Salin file ini ke MQL5/Experts, lalu Compile di MetaEditor.   |
//| 2. MT5: Tools > Options > Expert Advisors >                      |
//|    centang "Allow WebRequest for listed URL" dan tambahkan       |
//|    URL Firebase kamu, contoh:                                    |
//|    https://fe-trade-xxxxx-default-rtdb.asia-southeast1.firebasedatabase.app
//| 3. Login MT5 ke akun Exness Standard Cent (USC).                 |
//| 4. Pasang EA ini di chart apa saja, isi FirebaseURL dan          |
//|    PairCode yang sama persis dengan di FE Trade.                 |
//| 5. Nyalakan tombol Algo Trading.                                 |
//|                                                                  |
//| KEAMANAN: PairCode adalah kunci rahasia. Jangan bagikan ke       |
//| siapa pun. Siapa pun yang tahu URL Firebase + PairCode bisa      |
//| mengirim perintah order ke EA ini.                               |
//+------------------------------------------------------------------+
#property strict
#property version   "1.00"
#include <Trade\Trade.mqh>

input string FirebaseURL = "";        // URL Realtime Database, tanpa garis miring di akhir
input string PairCode    = "";        // Kode pairing dari FE Trade (rahasia)
input int    PollSeconds = 2;         // Jeda polling Firebase (detik)
input long   MagicNumber = 260101;    // Magic number order FE Trade

CTrade trade;
string g_base = "";
string g_reqSymbol = "ETHUSDc";
string g_reqTf = "15m";
string g_lastCommandId = "";
int    g_tickCount = 0;

string CentSymbols[] = {
   "ETHUSDc","BTCUSDc","XAUUSDc","XAGUSDc",
   "EURUSDc","GBPUSDc","USDJPYc","USDCHFc","USDCADc","AUDUSDc","NZDUSDc",
   "EURGBPc","EURJPYc","GBPJPYc","AUDJPYc","CADJPYc","CHFJPYc",
   "EURAUDc","EURCADc","EURCHFc","EURNZDc","GBPAUDc","GBPCADc",
   "GBPCHFc","GBPNZDc","AUDCADc","AUDCHFc","AUDNZDc","NZDJPYc","USDHKDc",
   "USOILc","UKOILc","USTECc","US30c","US500c"
};

//+------------------------------------------------------------------+
//| Util JSON sederhana (field datar)                                |
//+------------------------------------------------------------------+
string JsonStr(const string json, const string key)
{
   string pat = "\"" + key + "\"";
   int p = StringFind(json, pat);
   if(p < 0) return "";
   p = StringFind(json, ":", p + StringLen(pat));
   if(p < 0) return "";
   p++;
   while(p < StringLen(json) && (StringGetCharacter(json,p)==' ' || StringGetCharacter(json,p)=='\t')) p++;
   if(p >= StringLen(json) || StringGetCharacter(json,p) != '"') return "";
   p++;
   string out = "";
   while(p < StringLen(json))
   {
      ushort ch = StringGetCharacter(json, p);
      if(ch == '\\' && p + 1 < StringLen(json)) { p++; out += ShortToString(StringGetCharacter(json,p)); p++; continue; }
      if(ch == '"') break;
      out += ShortToString(ch);
      p++;
   }
   return out;
}

double JsonNum(const string json, const string key, double def = 0)
{
   string pat = "\"" + key + "\"";
   int p = StringFind(json, pat);
   if(p < 0) return def;
   p = StringFind(json, ":", p + StringLen(pat));
   if(p < 0) return def;
   p++;
   while(p < StringLen(json) && (StringGetCharacter(json,p)==' ' || StringGetCharacter(json,p)=='\t')) p++;
   int start = p;
   while(p < StringLen(json))
   {
      ushort ch = StringGetCharacter(json, p);
      if((ch>='0' && ch<='9') || ch=='-' || ch=='+' || ch=='.' || ch=='e' || ch=='E') p++;
      else break;
   }
   if(p == start) return def;
   return StringToDouble(StringSubstr(json, start, p - start));
}

bool JsonBool(const string json, const string key)
{
   string pat = "\"" + key + "\"";
   int p = StringFind(json, pat);
   if(p < 0) return false;
   return StringFind(json, "true", p) >= 0 && StringFind(json, "true", p) < p + StringLen(pat) + 8;
}

string Num(double v, int digits = 8)
{
   string s = DoubleToString(v, digits);
   // rapikan nol di belakang
   if(StringFind(s, ".") >= 0)
   {
      while(StringLen(s) > 0 && StringGetCharacter(s, StringLen(s)-1) == '0')
         s = StringSubstr(s, 0, StringLen(s)-1);
      if(StringLen(s) > 0 && StringGetCharacter(s, StringLen(s)-1) == '.')
         s = StringSubstr(s, 0, StringLen(s)-1);
   }
   if(s == "-0" || s == "") s = "0";
   return s;
}

//+------------------------------------------------------------------+
//| HTTP ke Firebase                                                 |
//+------------------------------------------------------------------+
bool Http(const string method, const string path, const string body, string &response)
{
   string url = g_base + path;
   char data[], result[];
   string headers = "Content-Type: application/json\r\n";
   if(StringLen(body) > 0) StringToCharArray(body, data, 0, WHOLE_ARRAY, CP_UTF8);
   // buang null terminator dari StringToCharArray
   if(ArraySize(data) > 0 && data[ArraySize(data)-1] == 0) ArrayResize(data, ArraySize(data)-1);
   string resultHeaders;
   ResetLastError();
   int code = WebRequest(method, url, headers, 8000, data, result, resultHeaders);
   if(code == -1)
   {
      Print("FETradeBridge: WebRequest gagal, error ", GetLastError(),
            ". Pastikan URL Firebase diizinkan di Tools > Options > Expert Advisors.");
      return false;
   }
   response = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   if(code < 200 || code >= 300)
   {
      Print("FETradeBridge: HTTP ", code, " ", method, " ", path, " -> ", response);
      return false;
   }
   return true;
}

bool PutJson(const string path, const string body)
{
   string resp;
   return Http("PUT", path, body, resp);
}

void WriteResult(const string id, bool ok, const string message)
{
   string body = "{\"id\":\"" + id + "\",\"ok\":" + (ok ? "true" : "false") +
                 ",\"message\":\"" + message + "\",\"ts\":" + IntegerToString((long)TimeGMT()) + "}";
   PutJson("/result.json", body);
}

//+------------------------------------------------------------------+
//| Validasi & order                                                 |
//+------------------------------------------------------------------+
bool IsCentSymbol(const string sym)
{
   for(int i = 0; i < ArraySize(CentSymbols); i++)
   {
      if(CentSymbols[i] == sym) return true;
   }
   return false;
}

double NormalizeLot(const string sym, double lot)
{
   double minLot = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   double step   = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(step <= 0) step = 0.01;
   lot = MathFloor(lot / step) * step;
   lot = MathMax(minLot, MathMin(maxLot, lot));
   return NormalizeDouble(lot, 2);
}

// Jarak harga untuk target profit (mata uang akun, USC) pada lot tertentu.
double TpDistance(const string sym, double lot, double tpUSC)
{
   if(tpUSC <= 0 || lot <= 0) return 0;
   double tickValue = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   if(tickValue <= 0 || tickSize <= 0) return 0;
   double valuePerPrice = (tickValue / tickSize) * lot; // USC per 1.0 gerak harga
   if(valuePerPrice <= 0) return 0;
   return tpUSC / valuePerPrice;
}

bool SendMarket(const string sym, bool buy, double lot, double sl, double tp, const string comment, string &err)
{
   MqlTick tick;
   if(!SymbolInfoTick(sym, tick)) { err = "Harga " + sym + " tidak tersedia"; return false; }
   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   sl = sl > 0 ? NormalizeDouble(sl, digits) : 0;
   tp = tp > 0 ? NormalizeDouble(tp, digits) : 0;
   bool ok = buy ? trade.Buy(lot, sym, tick.ask, sl, tp, comment)
                 : trade.Sell(lot, sym, tick.bid, sl, tp, comment);
   if(!ok) err = "Order gagal: " + IntegerToString((long)trade.ResultRetcode()) + " " + trade.ResultComment();
   return ok;
}

bool SendLimit(const string sym, bool buy, double lot, double price, double sl, double tp, const string comment, string &err)
{
   int digits = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   price = NormalizeDouble(price, digits);
   sl = sl > 0 ? NormalizeDouble(sl, digits) : 0;
   tp = tp > 0 ? NormalizeDouble(tp, digits) : 0;
   bool ok = buy ? trade.BuyLimit(lot, price, sym, sl, tp, ORDER_TIME_GTC, 0, comment)
                 : trade.SellLimit(lot, price, sym, sl, tp, ORDER_TIME_GTC, 0, comment);
   if(!ok) err = "Limit " + DoubleToString(price, digits) + " gagal: " +
                 IntegerToString((long)trade.ResultRetcode()) + " " + trade.ResultComment();
   return ok;
}

void ExecuteCommand(const string json)
{
   string id   = JsonStr(json, "id");
   string type = JsonStr(json, "type");
   if(id == "" || id == g_lastCommandId) return;
   g_lastCommandId = id;

   string sym  = JsonStr(json, "symbol");
   string side = JsonStr(json, "side");
   bool buy = (side == "BUY");
   string err = "";
   bool ok = false;
   string msg = "";

   if(type == "order")
   {
      if(!IsCentSymbol(sym)) { WriteResult(id, false, "Pair bukan pair cent Exness: " + sym); return; }
      SymbolSelect(sym, true);
      double lot = NormalizeLot(sym, JsonNum(json, "lot", 0.01));
      ok = SendMarket(sym, buy, lot, JsonNum(json, "sl"), JsonNum(json, "tp"), "FETrade", err);
      msg = ok ? ("Order " + side + " " + sym + " " + DoubleToString(lot,2) + " lot cent terkirim") : err;
   }
   else if(type == "mass")
   {
      if(!IsCentSymbol(sym)) { WriteResult(id, false, "Pair bukan pair cent Exness: " + sym); return; }
      SymbolSelect(sym, true);
      double lot   = NormalizeLot(sym, JsonNum(json, "lot", 0.1));
      double grid  = JsonNum(json, "grid", 6);
      int    count = (int)JsonNum(json, "count", 20);
      double tpUSC = JsonNum(json, "tpUSC", 100);
      double base  = JsonNum(json, "basePrice", 0);
      bool firstMarket = JsonBool(json, "firstMarket");
      if(count < 1) count = 1;
      if(count > 100) count = 100;
      if(grid <= 0) { WriteResult(id, false, "Jarak antar entry harus lebih dari 0"); return; }

      MqlTick tick;
      if(!SymbolInfoTick(sym, tick)) { WriteResult(id, false, "Harga " + sym + " tidak tersedia"); return; }
      if(base <= 0) base = buy ? tick.ask : tick.bid;

      double tpDist = TpDistance(sym, lot, tpUSC);
      int placed = 0;
      string firstErr = "";
      for(int i = 0; i < count; i++)
      {
         double price = buy ? base - i * grid : base + i * grid;
         double tp = tpDist > 0 ? (buy ? price + tpDist : price - tpDist) : 0;
         bool oneOk;
         string oneErr = "";
         if(i == 0 && firstMarket)
            oneOk = SendMarket(sym, buy, lot, 0, tp, "FETradeMass", oneErr);
         else
            oneOk = SendLimit(sym, buy, lot, price, 0, tp, "FETradeMass", oneErr);
         if(oneOk) placed++;
         else if(firstErr == "") firstErr = oneErr;
      }
      ok = placed > 0;
      msg = "Entry massal " + side + " " + sym + ": " + IntegerToString(placed) + "/" +
            IntegerToString(count) + " entry terpasang" + (firstErr != "" ? (". Gagal pertama: " + firstErr) : "");
   }
   else if(type == "cancelMass")
   {
      int removed = 0;
      for(int i = OrdersTotal() - 1; i >= 0; i--)
      {
         ulong ticket = OrderGetTicket(i);
         if(ticket == 0 || !OrderSelect(ticket)) continue;
         if(OrderGetInteger(ORDER_MAGIC) != MagicNumber) continue;
         if(StringFind(OrderGetString(ORDER_COMMENT), "FETradeMass") < 0) continue;
         if(trade.OrderDelete(ticket)) removed++;
      }
      ok = true;
      msg = IntegerToString(removed) + " pending entry massal dihapus";
   }
   else if(type == "close")
   {
      ulong ticket = (ulong)JsonNum(json, "ticket", 0);
      ok = ticket > 0 && trade.PositionClose(ticket);
      msg = ok ? "Posisi ditutup" : ("Tutup posisi gagal: " + IntegerToString((long)trade.ResultRetcode()) + " " + trade.ResultComment());
   }
   else
   {
      WriteResult(id, false, "Perintah tidak dikenal: " + type);
      return;
   }

   Print("FETradeBridge: ", msg);
   WriteResult(id, ok, msg);
   PutJson("/command.json", "null");
}

//+------------------------------------------------------------------+
//| State akun, quotes, posisi, history                              |
//+------------------------------------------------------------------+
string BuildState()
{
   string s = "{";
   s += "\"ts\":" + IntegerToString((long)TimeGMT());
   s += ",\"account\":{";
   s += "\"login\":" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN));
   s += ",\"server\":\"" + AccountInfoString(ACCOUNT_SERVER) + "\"";
   s += ",\"currency\":\"" + AccountInfoString(ACCOUNT_CURRENCY) + "\"";
   s += ",\"balance\":" + Num(AccountInfoDouble(ACCOUNT_BALANCE), 2);
   s += ",\"equity\":" + Num(AccountInfoDouble(ACCOUNT_EQUITY), 2);
   s += ",\"floating\":" + Num(AccountInfoDouble(ACCOUNT_PROFIT), 2);
   s += ",\"marginFree\":" + Num(AccountInfoDouble(ACCOUNT_MARGIN_FREE), 2);
   s += "}";

   s += ",\"quotes\":{";
   bool first = true;
   for(int i = 0; i < ArraySize(CentSymbols); i++)
   {
      string sym = CentSymbols[i];
      SymbolSelect(sym, true);
      MqlTick tick;
      if(!SymbolInfoTick(sym, tick) || tick.bid <= 0) continue;
      if(!first) s += ",";
      first = false;
      s += "\"" + sym + "\":{\"bid\":" + Num(tick.bid) + ",\"ask\":" + Num(tick.ask) + "}";
   }
   s += "}";

   s += ",\"positions\":[";
   first = true;
   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(!first) s += ",";
      first = false;
      s += "{\"ticket\":" + IntegerToString((long)ticket);
      s += ",\"symbol\":\"" + PositionGetString(POSITION_SYMBOL) + "\"";
      s += ",\"type\":\"" + (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? "BUY" : "SELL") + "\"";
      s += ",\"lot\":" + Num(PositionGetDouble(POSITION_VOLUME), 2);
      s += ",\"open\":" + Num(PositionGetDouble(POSITION_PRICE_OPEN));
      s += ",\"current\":" + Num(PositionGetDouble(POSITION_PRICE_CURRENT));
      s += ",\"sl\":" + Num(PositionGetDouble(POSITION_SL));
      s += ",\"tp\":" + Num(PositionGetDouble(POSITION_TP));
      s += ",\"profit\":" + Num(PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP) + PositionGetDouble(POSITION_COMMISSION), 2);
      s += ",\"time\":" + IntegerToString((long)PositionGetInteger(POSITION_TIME));
      s += ",\"magic\":" + IntegerToString(PositionGetInteger(POSITION_MAGIC));
      s += "}";
   }
   s += "]";

   s += ",\"pendings\":[";
   first = true;
   for(int i = 0; i < OrdersTotal(); i++)
   {
      ulong ticket = OrderGetTicket(i);
      if(ticket == 0 || !OrderSelect(ticket)) continue;
      if(!first) s += ",";
      first = false;
      ENUM_ORDER_TYPE t = (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE);
      string tn = (t == ORDER_TYPE_BUY_LIMIT) ? "BUY LIMIT" : (t == ORDER_TYPE_SELL_LIMIT) ? "SELL LIMIT" :
                  (t == ORDER_TYPE_BUY_STOP) ? "BUY STOP" : (t == ORDER_TYPE_SELL_STOP) ? "SELL STOP" : "PENDING";
      s += "{\"ticket\":" + IntegerToString((long)ticket);
      s += ",\"symbol\":\"" + OrderGetString(ORDER_SYMBOL) + "\"";
      s += ",\"type\":\"" + tn + "\"";
      s += ",\"lot\":" + Num(OrderGetDouble(ORDER_VOLUME_CURRENT), 2);
      s += ",\"open\":" + Num(OrderGetDouble(ORDER_PRICE_OPEN));
      s += ",\"sl\":" + Num(OrderGetDouble(ORDER_SL));
      s += ",\"tp\":" + Num(OrderGetDouble(ORDER_TP));
      s += ",\"magic\":" + IntegerToString(OrderGetInteger(ORDER_MAGIC));
      s += "}";
   }
   s += "]";

   s += ",\"history\":[";
   if(HistorySelect(TimeCurrent() - 7 * 24 * 3600, TimeCurrent()))
   {
      int total = HistoryDealsTotal();
      int shown = 0;
      first = true;
      for(int i = total - 1; i >= 0 && shown < 30; i--)
      {
         ulong deal = HistoryDealGetTicket(i);
         if(deal == 0) continue;
         if(HistoryDealGetInteger(deal, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
         if(!first) s += ",";
         first = false;
         shown++;
         s += "{\"ticket\":" + IntegerToString((long)deal);
         s += ",\"symbol\":\"" + HistoryDealGetString(deal, DEAL_SYMBOL) + "\"";
         s += ",\"type\":\"" + (HistoryDealGetInteger(deal, DEAL_TYPE) == DEAL_TYPE_BUY ? "BUY" : "SELL") + "\"";
         s += ",\"lot\":" + Num(HistoryDealGetDouble(deal, DEAL_VOLUME), 2);
         s += ",\"price\":" + Num(HistoryDealGetDouble(deal, DEAL_PRICE));
         s += ",\"profit\":" + Num(HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_SWAP) + HistoryDealGetDouble(deal, DEAL_COMMISSION), 2);
         s += ",\"time\":" + IntegerToString((long)HistoryDealGetInteger(deal, DEAL_TIME));
         s += "}";
      }
   }
   s += "]}";
   return s;
}

ENUM_TIMEFRAMES TfFromString(const string tf)
{
   if(tf == "1m")  return PERIOD_M1;
   if(tf == "5m")  return PERIOD_M5;
   if(tf == "15m") return PERIOD_M15;
   if(tf == "1h")  return PERIOD_H1;
   if(tf == "4h")  return PERIOD_H4;
   if(tf == "1d")  return PERIOD_D1;
   return PERIOD_M15;
}

string CandlesJson(const string sym, const string tf, int count)
{
   MqlRates rates[];
   int copied = CopyRates(sym, TfFromString(tf), 0, count, rates);
   string s = "[";
   if(copied > 0)
   {
      for(int i = 0; i < copied; i++)
      {
         if(i > 0) s += ",";
         s += "[" + IntegerToString((long)rates[i].time * 1000) + "," + Num(rates[i].open) + "," +
              Num(rates[i].high) + "," + Num(rates[i].low) + "," + Num(rates[i].close) + "," +
              Num((double)rates[i].tick_volume, 0) + "]";
      }
   }
   s += "]";
   return s;
}

void WriteCandles()
{
   if(!IsCentSymbol(g_reqSymbol)) return;
   SymbolSelect(g_reqSymbol, true);
   string s = "{\"ts\":" + IntegerToString((long)TimeGMT());
   s += ",\"symbol\":\"" + g_reqSymbol + "\",\"tf\":\"" + g_reqTf + "\"";
   s += ",\"rows\":" + CandlesJson(g_reqSymbol, g_reqTf, 500);
   s += ",\"mtf\":{";
   s += "\"15m\":" + CandlesJson(g_reqSymbol, "15m", 300);
   s += ",\"1h\":" + CandlesJson(g_reqSymbol, "1h", 300);
   s += ",\"4h\":" + CandlesJson(g_reqSymbol, "4h", 300);
   s += ",\"1d\":" + CandlesJson(g_reqSymbol, "1d", 300);
   s += "}}";
   PutJson("/candles.json", s);
}

//+------------------------------------------------------------------+
//| Siklus utama                                                     |
//+------------------------------------------------------------------+
int OnInit()
{
   string url = FirebaseURL;
   while(StringLen(url) > 0 && StringGetCharacter(url, StringLen(url)-1) == '/')
      url = StringSubstr(url, 0, StringLen(url)-1);
   if(url == "" || PairCode == "")
   {
      Print("FETradeBridge: isi FirebaseURL dan PairCode dulu di pengaturan EA.");
      return INIT_PARAMETERS_INCORRECT;
   }
   g_base = url + "/feTrade/" + PairCode;
   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(50);
   if(AccountInfoString(ACCOUNT_CURRENCY) != "USC")
      Print("FETradeBridge: PERINGATAN mata uang akun ", AccountInfoString(ACCOUNT_CURRENCY),
            ", bukan USC. FE Trade dirancang untuk akun Exness Standard Cent.");
   EventSetTimer(MathMax(1, PollSeconds));
   Print("FETradeBridge aktif. Akun ", AccountInfoInteger(ACCOUNT_LOGIN),
         " ", AccountInfoString(ACCOUNT_SERVER), " ", AccountInfoString(ACCOUNT_CURRENCY));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
}

void OnTimer()
{
   g_tickCount++;
   string resp;

   // Permintaan pair/timeframe dari FE Trade
   if(Http("GET", "/request.json", "", resp) && resp != "null" && resp != "")
   {
      string sym = JsonStr(resp, "symbol");
      string tf  = JsonStr(resp, "tf");
      if(sym != "" && IsCentSymbol(sym)) g_reqSymbol = sym;
      if(tf != "") g_reqTf = tf;
   }

   // Perintah order dari FE Trade
   if(Http("GET", "/command.json", "", resp) && resp != "null" && resp != "")
      ExecuteCommand(resp);

   // Kirim state akun/quotes/posisi
   PutJson("/state.json", BuildState());

   // Candle lebih jarang (tiap 5 polling)
   if(g_tickCount % 5 == 1) WriteCandles();
}

void OnTick()
{
   // Semua pekerjaan lewat timer agar tidak membebani tick.
}
//+------------------------------------------------------------------+
