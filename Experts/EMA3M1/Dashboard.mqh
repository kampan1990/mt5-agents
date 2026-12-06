//+------------------------------------------------------------------+
//| Dashboard.mqh - แดชบอร์ดบนกราฟ แยกตาม Timeframe                    |
//| EMA3M1 EA | Version: 1.1.0                                        |
//+------------------------------------------------------------------+
#property strict

struct DashRow
{
   string tf;
   bool   on;
   bool   ready;
   double e55, e720, e1440;
   int    trend;      // 1 / -1 / 0
   bool   squeeze;
   string sig;
   int    pos;
   double pl;
};

class CDashboard
{
private:
   string m_p;       // prefix ของ object
   int    m_x, m_y, m_rows;
   int    m_dg;
   color  m_bg, m_fg, m_dim, m_up, m_dn, m_warn;
   int    m_cx[9];   // ตำแหน่ง x ของแต่ละคอลัมน์

   void Label(const string name, const int x, const int y, const string txt, const color c, const int size = 9)
   {
      string n = m_p + name;
      if(ObjectFind(0, n) < 0)
      {
         ObjectCreate(0, n, OBJ_LABEL, 0, 0, 0);
         ObjectSetInteger(0, n, OBJPROP_CORNER, CORNER_LEFT_UPPER);
         ObjectSetInteger(0, n, OBJPROP_ANCHOR, ANCHOR_LEFT_UPPER);
         ObjectSetString(0, n, OBJPROP_FONT, "Consolas");
         ObjectSetInteger(0, n, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, n, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, n, OBJPROP_ZORDER, 1);
      }
      ObjectSetInteger(0, n, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, n, OBJPROP_YDISTANCE, y);
      ObjectSetInteger(0, n, OBJPROP_FONTSIZE, size);
      ObjectSetInteger(0, n, OBJPROP_COLOR, c);
      ObjectSetString(0, n, OBJPROP_TEXT, txt);
   }

   void Button(const string name, const int x, const int y, const bool on)
   {
      string n = m_p + name;
      if(ObjectFind(0, n) < 0)
      {
         ObjectCreate(0, n, OBJ_BUTTON, 0, 0, 0);
         ObjectSetInteger(0, n, OBJPROP_CORNER, CORNER_LEFT_UPPER);
         ObjectSetInteger(0, n, OBJPROP_XSIZE, 44);
         ObjectSetInteger(0, n, OBJPROP_YSIZE, 17);
         ObjectSetInteger(0, n, OBJPROP_FONTSIZE, 8);
         ObjectSetInteger(0, n, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, n, OBJPROP_ZORDER, 2);
      }
      ObjectSetInteger(0, n, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, n, OBJPROP_YDISTANCE, y);
      ObjectSetString(0, n, OBJPROP_TEXT, on ? "ON" : "OFF");
      ObjectSetInteger(0, n, OBJPROP_COLOR, clrWhite);
      ObjectSetInteger(0, n, OBJPROP_BGCOLOR, on ? C'30,130,60' : C'110,110,110');
      ObjectSetInteger(0, n, OBJPROP_BORDER_COLOR, C'60,60,60');
      ObjectSetInteger(0, n, OBJPROP_STATE, false);
   }

public:
   void Init(const int rows, const int digits)
   {
      m_p = "E3D_"; m_rows = rows; m_dg = digits; m_x = 10; m_y = 20;
      m_bg = C'24,28,36'; m_fg = clrWhiteSmoke; m_dim = C'140,145,155';
      m_up = C'80,200,120'; m_dn = C'240,100,100'; m_warn = C'240,190,70';
      int xs[9] = {0, 48, 100, 190, 280, 370, 440, 590, 650};
      for(int i = 0; i < 9; i++) m_cx[i] = m_x + 8 + xs[i];

      string bg = m_p + "bg";
      ObjectCreate(0, bg, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, bg, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, bg, OBJPROP_XDISTANCE, m_x);
      ObjectSetInteger(0, bg, OBJPROP_YDISTANCE, m_y);
      ObjectSetInteger(0, bg, OBJPROP_XSIZE, 740);
      ObjectSetInteger(0, bg, OBJPROP_YSIZE, 62 + rows * 22);
      ObjectSetInteger(0, bg, OBJPROP_BGCOLOR, m_bg);
      ObjectSetInteger(0, bg, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, bg, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, bg, OBJPROP_HIDDEN, true);
      ObjectSetInteger(0, bg, OBJPROP_ZORDER, 0);
   }

   void Destroy() { ObjectsDeleteAll(0, m_p); }

   // คืน index ของแถวที่กดปุ่ม หรือ -1
   int ClickedRow(const string obj)
   {
      string pre = m_p + "btn";
      if(StringFind(obj, pre) != 0) return -1;
      return (int)StringToInteger(StringSubstr(obj, StringLen(pre)));
   }

   void Update(DashRow &rows[], const double equity, const double ddPct, const double maxDD, const bool halted)
   {
      int y = m_y + 6;
      string head = "EMA3M1 | " + _Symbol + " | Equity " + DoubleToString(equity, 2) +
                    " | DD " + DoubleToString(ddPct, 2) + "% / " + DoubleToString(maxDD, 1) + "%";
      Label("title", m_cx[0], y, head, halted ? m_dn : m_fg, 10);
      if(halted) Label("halt", m_cx[6] + 40, y, "** HALTED (Max DD) **", m_dn, 10);
      else       Label("halt", m_cx[6] + 40, y, "", m_dn, 10);

      y += 24;
      string hd[9] = {"TF", "Trade", "EMA55", "EMA720", "EMA1440", "Trend", "Signal (แท่งล่าสุด)", "Pos", "P/L"};
      for(int i = 0; i < 9; i++) Label("h" + IntegerToString(i), m_cx[i], y, hd[i], m_dim, 8);

      for(int r = 0; r < m_rows; r++)
      {
         y += 22;
         string k = IntegerToString(r);
         Label("tf" + k, m_cx[0], y + 1, rows[r].tf, rows[r].on ? m_fg : m_dim, 10);
         Button("btn" + k, m_cx[1], y, rows[r].on);

         if(!rows[r].ready)
         {
            Label("a" + k, m_cx[2], y + 2, "รอข้อมูล/ประวัติไม่พอ...", m_warn, 9);
            for(int c = 3; c < 9; c++) Label("c" + IntegerToString(c) + "_" + k, m_cx[c], y + 2, "", m_dim, 9);
            continue;
         }
         Label("a" + k, m_cx[2], y + 2, DoubleToString(rows[r].e55, m_dg),   m_fg, 9);
         Label("c3_" + k, m_cx[3], y + 2, DoubleToString(rows[r].e720, m_dg),  m_fg, 9);
         Label("c4_" + k, m_cx[4], y + 2, DoubleToString(rows[r].e1440, m_dg), m_fg, 9);

         string tt; color tc;
         if(rows[r].squeeze)        { tt = "SIDEWAYS"; tc = m_warn; }
         else if(rows[r].trend > 0) { tt = "UP";       tc = m_up; }
         else if(rows[r].trend < 0) { tt = "DOWN";     tc = m_dn; }
         else                       { tt = "MIXED";    tc = m_dim; }
         Label("c5_" + k, m_cx[5], y + 2, tt, tc, 9);

         color sc = (StringFind(rows[r].sig, "BUY") >= 0) ? m_up : ((StringFind(rows[r].sig, "SELL") >= 0) ? m_dn : m_dim);
         Label("c6_" + k, m_cx[6], y + 2, rows[r].sig, sc, 9);
         Label("c7_" + k, m_cx[7], y + 2, IntegerToString(rows[r].pos), m_fg, 9);
         Label("c8_" + k, m_cx[8], y + 2, (rows[r].pos > 0 ? DoubleToString(rows[r].pl, 2) : "-"),
               rows[r].pl > 0 ? m_up : (rows[r].pl < 0 ? m_dn : m_dim), 9);
      }
      ChartRedraw(0);
   }
};
