"""UI replay, trade family (presentation/ui/menus/ui_trade.h, X4LAN_UI_TRADE in native_gate_ui_replay_core.lua; default off, stop 164).

Covers the Lua half under LuaJIT with a mocked gate and world, in both session modes (coop: every slot `player`, one wallet;
factions: slot 2 is x4lan_player2 with its own account): the wrapped trade globals capture and nothing runs, every client
makes the same stock call at the apply in the slot's faction scope, the portable trade offer reference (resolved again at
the apply, refused when it changed), the authority rule (the slot's faction, no other slot's ship, the own ship only through
the trade computer), the docked trade's signal for every slot next to the events family, the FFI events' path, the test
fund, the receipt and money rows, the trade view of factions mode, the scripted ops; the mirrors (family bit, ops, the
globals, the hooked exports against the inventory and the generated table, the specs against the stock prototypes); the
real probe arming the family on the mocked gate; the option checker and the builder. The native half is tested in C:
src/native/engine/presentation/ui/menus/tests/test_ui_trade.h."""
import hashlib
import os
from pathlib import Path
import re
import sys
import unittest
from native_text import code, module  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT/'tests'))
sys.path.insert(0, str(ROOT/'tools/dev'))
import test_native_gate_ui_replay as uirep  # noqa: E402
import ui_guard_inventory as inv  # noqa: E402

ENGINE = ROOT/'src/native/engine'
# The gate includes these declarations separately so C and Rust share the same trade tables.
TRADE_H = module(ENGINE/'presentation/ui/menus/ui_trade/types.h') + module(ENGINE/'presentation/ui/menus/ui_trade/c_shared.h')
REPLAY_H = module(ENGINE/'presentation/ui/replay/ui_replay/types.h')
INPUTS_H = module(ENGINE/'players/input/pilot_inputs/shared.h')
TABLE = (ENGINE/'presentation/ui/replay/ui_guard_table.h').read_text(encoding='utf-8')
X4RE = Path(os.environ.get('X4LAN_X4RE', ROOT.parent/'x4-re'))

# The world both clients share: slot 1's ship 100 (`player`), slot 2's ship 200, station 300 (slot 2's faction), station 400
# (`player`), a player ship 500 that is no slot ship. OWNERS['200'] and OWNERS['300'] say the mode: 'x4lan_player2' factions,
# 'player' coop. Station 300 sells energycells (offer 9001) and buys ore (9002); the gate's faction scope sets SCOPE.
WORLD = r'''
  KNOWN['400']='99887766';KNOWN['500']='12121212';KNOWN['4242']='42424242'
  SLOT_SHIPS={['100']=1,['200']=2}
  OWNERS={['100']='player',['200']='x4lan_player2',['300']='x4lan_player2',['400']='player',['500']='player'}
  SCOPE='player';scopes={};runs={};MONEY={[1]=500000,[2]=1234500};for k=3,8 do MONEY[k]=1234500 end;LOOP={}
  local function dec(id)
    if type(id)=='cdata' then return (tostring(id):gsub('ULL$','')) end
    if type(id)=='number' then return string.format('%.0f',id) end
    return ids[id]
  end
  DEC=dec
  env.GetComponentData=function(id,key)
    local d=dec(id)
    if key=='owner' then return OWNERS[d] end
    if key=='money' then return d=='200' and 10 or 0 end
  end
  OFFERS={['300']={{id='9001',ware='energycells',isselloffer=true},{id='9002',ware='ore',isbuyoffer=true}}}
  TRADE_LIST_CALLS={}
  local function offers(station) local out={};for i,o in ipairs(OFFERS[dec(station)] or {}) do out[i]={id=make_id(o.id),ware=o.ware,isbuyoffer=o.isbuyoffer,isselloffer=o.isselloffer,ismissionoffer=o.ismissionoffer} end;return out end
  env.GetTradeList=function(station,ware,onlyknown)
    TRADE_LIST_CALLS[#TRADE_LIST_CALLS+1]={station=dec(station),ware=ware,onlyknown=onlyknown,n=select('#',station,ware,onlyknown)}
    if HIDE_WHEN_ONLYKNOWN and onlyknown~=false then return {} end
    return offers(station)
  end
  env.GetTradeData=function(offer)
    for station,list in pairs(OFFERS) do for _,o in ipairs(list) do if o.id==ids[offer] then return {station=make_id(station),ware=o.ware} end end end
    return {}
  end
  local function record(name) return function(...)
    local args,n={...},select('#',...);local out={}
    for i=1,n do out[i]=(type(args[i])=='userdata' or type(args[i])=='cdata') and 'id:'..tostring(dec(args[i])) or tostring(args[i]) end
    stock_calls[#stock_calls+1]=name..'('..table.concat(out,';')..')@'..SCOPE
  end end
  for _,name in ipairs({'AddTradeToShipQueue','TransferPlayerMoneyTo','TransferMoneyToPlayer','SetContainerWarePriceOverride','ClearContainerWarePriceOverride',
    'SetContainerStockLimitOverride','ClearContainerStockLimitOverride','SetMinBudget','SetMaxBudget','SignalObject','SetVirtualCargoMode'}) do env[name]=record(name) end
  env.GetPlayerMoney=function() return 777 end
  env.GetTradeShipList=function() return {{shipid=make_id('500')}} end
  gate.ui_replay_local=function() return LOCAL or 0 end
  gate.ui_trade_scope=function(slot)
    local f=OWNERS[slot==1 and '100' or '200']
    if not f then return -1 end
    if f=='player' then return 0 end
    SCOPE=f;scopes[#scopes+1]=slot;return 1
  end
  gate.ui_trade_scope_end=function() SCOPE='player';return SCOPE_END or 1 end
  gate.ui_trade_subject=function(hex) return gate.ui_replay_resolve(hex:sub(3,26)) end
  gate.ui_trade_run=function(slot,hex) runs[#runs+1]=slot..':'..hex;return 1,'SetContainerTradeRule' end
  gate.ui_trade_money=function(slot) return MONEY[slot] end
  gate.ui_trade_frame=function() return 'UITRADE_1:'..MONEY[1]..','..MONEY[2] end
  gate.ui_trade_status=function() return 'ui_trade=live' end
  C.GetPlayerID=function() return 4242ULL end
  C.AddPlayerMoney=function(cents) stock_calls[#stock_calls+1]='AddPlayerMoney('..tostring(cents)..')@'..SCOPE end
  C.HasShipTradeLoopCargoReservationOverride=function(id) return LOOP[dec(id)] or false end
  C.SetShipTradeLoopCargoReservationOverride=function(id,v) stock_calls[#stock_calls+1]='SetLoop:'..dec(id)..':'..tostring(v) end
  C.RemoveShipTradeLoopCargoReservationOverride=function(id) stock_calls[#stock_calls+1]='RemoveLoop:'..dec(id) end
  X4LAN_UI_REPLAY_STOCK=nil;NOTES={};SAID={}
  function trade_session(slot,extra)
    extra=extra or {}
    return X4LAN_UI_REPLAY_CORE.session({gate=gate,C=C,env=env,log=log,mask=extra.mask or 1024,slot_ships=function() return SLOT_SHIPS end,
      own_slot=slot,slots=2,fleet_tick=extra.fleet_tick,trade_fund=extra.fund,script=extra.script,company_of=extra.company_of,coop=extra.coop,
      apart=extra.apart and function() return true end,
      notify=function(text) NOTES[#NOTES+1]=text end,say=function(kind,text) SAID[#SAID+1]=kind..'|'..text end})
  end
'''


def client(coop=False):
    lua, g = uirep.client()
    lua.execute((ROOT/'src/lockstep/base/ui/sha256.lua').read_text(encoding='utf-8'))
    lua.execute(WORLD)
    if coop:
        lua.execute("OWNERS['200']='player';OWNERS['300']='player'")
    return lua, g


def values(table):
    return list(table.values()) if table is not None else []


def captured(lua, g, slot, code, mask=1024):
    """Run `code` on client `slot` in its UI (a local phase); the events it pushed."""
    lua.execute(f'S=trade_session({slot},{{mask={mask}}});LOCAL=1;{code};LOCAL=0')
    return values(g.pushed)


class MirrorTests(unittest.TestCase):
    def test_the_family_and_its_ops_agree_everywhere(self):
        lua, _ = uirep.client()
        self.assertEqual(lua.eval('X4LAN_UI_REPLAY_CORE.FAMILY.trade'), 1024)
        self.assertIn(code('UIREP_FAMILY_TRADE=1024'), code(INPUTS_H))
        families = sum(int(v) for v in re.search(r'UIREP_FAMILIES=([0-9|]+)', code(INPUTS_H, True)).group(1).split('|'))
        self.assertEqual(families & 1024, 1024)   # implemented (bits: docs/LOCKSTEP-REGISTRY.txt)
        self.assertEqual(inv.TRADE, 1024)
        # the trade menu's Confirm is open to a person when the family shares its calls, and only then
        self.assertTrue(lua.eval("X4LAN_UI_REPLAY_CORE.unblocked(1024)['MapMenu.buttonConfirmTrade']"))
        self.assertIsNone(lua.eval("X4LAN_UI_REPLAY_CORE.unblocked(1+4+128)['MapMenu.buttonConfirmTrade']"))
        self.assertIn('trade', uirep.options.UI_REPLAY_FAMILIES)
        self.assertIn('trade', uirep.players.UI_REPLAY_FAMILIES)
        self.assertEqual(lua.eval('X4LAN_UI_TRADE.OP_LUA'), int(re.search(r'#define UITRADE_OP_LUA (0x[0-9a-f]+)u', REPLAY_H).group(1), 16))
        self.assertEqual(lua.eval('X4LAN_UI_TRADE.OP_FFI'), int(re.search(r'#define UITRADE_OP_FFI (0x[0-9a-f]+)u', REPLAY_H).group(1), 16))
        globals_ = list(lua.eval('X4LAN_UI_TRADE.GLOBALS').values())
        self.assertEqual(len(globals_), int(re.search(r'#define UITRADE_LUA_GLOBALS (\d+)u', TRADE_H).group(1)))
        # true (all) keeps the first runs' families: trade is named, as events and flight are.
        self.assertEqual(lua.eval('X4LAN_UI_REPLAY_CORE.families(true)'), 63)

    def test_what_the_family_replays_is_left_to_it_by_the_guard(self):
        native_lua = re.findall(r'"(\w+)"', re.search(r'uitrade_lua_names\[\]=\{(.*?)\};', code(TRADE_H, True), re.S).group(1))
        native_ffi = re.findall(r'\{"(\w+)","(\w+)"\}', re.search(r'uitrade_defs\[UITRADE_HOOKS\]=\{(.*?)\};', code(TRADE_H, True), re.S).group(1))
        lua, _ = uirep.client()
        wrapped = [n for n in lua.eval('X4LAN_UI_TRADE.GLOBALS').values() if n != 'SignalObject']
        self.assertEqual(native_lua, wrapped)
        offers = list(lua.eval('X4LAN_UI_TRADE.OFFER_SETTINGS').values())
        self.assertEqual(native_ffi[1:7], list(zip(offers, ['Isb', 'Isb', 'Isi', 'Isi', 'Is', 'Is'], strict=True)))
        covered = {(kind, name) for (kind, name), (_, group, cov) in inv.INVENTORY.items() if cov & inv.TRADE}
        self.assertEqual(covered, {('lua', n) for n in native_lua} | {('ffi', n) for n, _ in native_ffi})
        for (kind, name), (_, group, cov) in inv.INVENTORY.items():
            if cov & inv.TRADE:
                self.assertEqual((group, cov), ('trade', inv.TRADE), name)
        rows = {m[0]: int(m[1]) for m in re.findall(r'\{"(\w+)",0x[0-9a-f]+u,UIGUARD_\w+,UIGUARD_G_\w+,(\d+)u,', TABLE)}
        self.assertEqual({n for n, c in rows.items() if c & 1024}, {n for _, n in covered})
        # What stays refused (the report's list) is still in the guard, uncovered.
        for name in ('ClearTradeQueue', 'TransferPlayerInventoryTo', 'TransferInventoryToPlayer', 'CreateTradeRule',
                     'UpdateTradeRule', 'RemoveTradeRule', 'SetPlayerTradeRuleDefault', 'UpdateSupplyOverrides', 'PauseProcessingModule',
                     'PauseProductionModule', 'SetPlayerTradeLoopCargoReservationSetting', 'SetBuildTaskTransferredMoney', 'AddPlayerMoney',
                     'ToggleFactionTradeRestriction', 'MakeRepairPriority'):
            self.assertEqual(rows[name], 0, name)

    def test_the_specs_follow_the_stock_prototypes(self):
        protos = X4RE/'data/ffi_prototypes.csv'
        if not protos.is_file():
            self.skipTest('x4-re with the FFI prototypes not at hand (X4LAN_X4RE)')
        text = protos.read_text(encoding='utf-8')
        letter = {'UniverseID': 'I', 'TradeRuleID': 'u', 'bool': 'b', 'int32_t': 'i', 'float': 'f'}
        for name, spec in re.findall(r'\{"(\w+)","(\w+)"\}', re.search(r'uitrade_defs\[UITRADE_HOOKS\]=\{(.*?)\};', code(TRADE_H, True), re.S).group(1)):
            proto = re.search(rf'void {name}\((.*?)\);', text).group(1)
            args = [a.strip().rsplit(' ', 1)[0] for a in proto.split(',')]
            got = ''.join('s' if a == 'const char*' else letter[a] for a in args)
            self.assertEqual(got, spec.replace('z', 's'), name)   # z: a string the menus may pass as NULL (every ware)


class CaptureTests(unittest.TestCase):
    def test_a_trade_is_captured_and_nothing_runs_here(self):
        lua, g = client()
        pushed = captured(lua, g, 2, "env.AddTradeToShipQueue(make_id('9001'),env.ConvertStringTo64Bit('200'),10,true)")
        self.assertEqual(values(g.stock_calls), [])
        self.assertEqual(len(pushed), 1)
        self.assertEqual(pushed[0][1], 0x58)
        self.assertTrue(pushed[0][2].startswith('01'))   # AddTradeToShipQueue, the wire's first global
        lua.execute(f"args,n=X4LAN_UI_REPLAY_CORE.decode_call(('{pushed[0][2]}'):sub(3),S.ctx)")
        self.assertEqual(lua.eval('n'), 4)
        self.assertEqual(lua.eval('args[1].w'), 'energycells')
        self.assertEqual(lua.eval('DEC(args[1].s)'), '300')
        # buy offer kind 2 (we buy from a sell offer), the station's own list, first of one
        self.assertEqual(lua.eval('args[1].c'), 2 + 16*1 + 4096*1)
        self.assertEqual(lua.eval('args[3]'), 10)
        self.assertEqual(lua.eval('args[4]'), True)
        self.assertEqual(g.S.captured, 1)

    def test_the_simulation_the_probe_and_an_apply_reach_the_stock_function(self):
        lua, g = client()
        lua.execute("S=trade_session(2);env.TransferPlayerMoneyTo(5,env.ConvertStringTo64Bit('300'))")
        self.assertEqual(values(g.stock_calls), ['TransferPlayerMoneyTo(5;id:300)@player'])
        self.assertEqual(values(g.pushed), [])

    def test_an_offer_that_is_in_no_list_is_refused_where_it_was_made(self):
        lua, g = client()
        pushed = captured(lua, g, 2, "env.AddTradeToShipQueue(make_id('9999'),env.ConvertStringTo64Bit('200'),10,true)")
        self.assertEqual(pushed, [])
        self.assertTrue(any('UI_REPLAY_REFUSED what=AddTradeToShipQueue why=offer' in line for line in values(g.logs)))

    def test_every_global_and_the_off_switch(self):
        lua, g = client()
        lua.execute('before=env.AddTradeToShipQueue;S=trade_session(1,{mask=7});same=before==env.AddTradeToShipQueue')
        self.assertTrue(g.same)
        lua, g = client()
        pushed = captured(lua, g, 2, '''
          local st=env.ConvertStringTo64Bit('300')
          env.TransferPlayerMoneyTo(100,st);env.TransferMoneyToPlayer(50,st);env.SetContainerWarePriceOverride(st,'ore',true,12.5)
          env.ClearContainerWarePriceOverride(st,'ore',true);env.SetContainerStockLimitOverride(st,'ore',100);env.ClearContainerStockLimitOverride(st,'ore')
          env.SetMinBudget(st,1000);env.SetMaxBudget(st,1500);env.SetVirtualCargoMode(make_id('200'),true,-1)''')
        self.assertEqual([p[2][:2] for p in pushed], ['02', '03', '04', '05', '06', '07', '08', '09', '0b'])
        self.assertEqual(values(g.stock_calls), [])


class NumericTradeShipTests(unittest.TestCase):
    """ConvertStringTo64Bit returns a Lua number for the map's executing freighter."""
    @staticmethod
    def world(slot):
        lua, g = client(coop=True)
        lua.execute("""
          env.ConvertStringTo64Bit=function(v) return tonumber(v) end
          KNOWN['925745']='abc12345';OWNERS['925745']='player'
          -- Model the gate's second lookup by portable identity after a load.
          gate.ui_replay_resolve=function(ref)
            for id,check in pairs(KNOWN) do if check==ref:sub(17) then return id end end
            return nil,'gone'
          end
          env.GetWareExchangeTradeList=function(ship,partner)
            PAIR=DEC(ship)..'/'..DEC(partner)
            return {{ware='energycells',id=make_id('9500'),isbuyoffer=true,amount=10}}
          end
        """)
        lua.execute(f"S=trade_session({slot},{{coop=true}})")
        return lua, g

    def order(self, setup="", ship="env.ConvertStringTo64Bit('925745')"):
        lua, g = self.world(1)
        lua.execute(f"""
          {setup}
          LOCAL=1
          local offer=env.GetWareExchangeTradeList(make_id('925745'),make_id('400'))[1]
          env.AddTradeToShipQueue(offer.id,{ship},4,false)
          LOCAL=0
        """)
        return [p[2] for p in values(g.pushed)]

    def test_numeric_exchange_reloads_the_freighter_by_identity_not_reused_number(self):
        word, = self.order()
        for slot, runtime in ((1, '925745'), (2, '925877')):
            lua, g = self.world(slot)
            if slot == 2:
                lua.execute("KNOWN['925745']='13572469';KNOWN['925877']='abc12345';OWNERS['925877']='player'")
            lua.execute(f"DUE={{[50]='1:88:{word}'}};S.apply(50)")
            self.assertEqual(values(g.stock_calls), [f'AddTradeToShipQueue(id:9500;{runtime};4;false)@player'])
            self.assertEqual(g.PAIR, runtime+'/400')
        # The existing 64-bit component form and the stock numeric form now agree byte for byte.
        self.assertEqual([word], self.order(ship="925745ULL"))

    def test_reused_number_after_sale_and_change_of_owner_cannot_trade(self):
        word, = self.order()
        for changed, reason in (("KNOWN['925745']='13572469'", "gone"), ("OWNERS['925745']='argon'", "not_owner")):
            lua, g = self.world(2)
            lua.execute(f"{changed};DUE={{[50]='1:88:{word}'}};S.apply(50)")
            self.assertFalse(values(g.stock_calls))
            self.assertIsNone(g.PAIR)
            self.assertTrue(any("what=AddTradeToShipQueue "+reason in line for line in values(g.logs)))

    def test_only_the_ship_moves_in_a_market_order_and_old_records_stay_readable(self):
        lua, g = self.world(1)
        lua.execute("""
          local K=X4LAN_UI_REPLAY_CORE
          LOCAL=1
          env.AddTradeToShipQueue(make_id('9001'),925745,925745,false,true)
          env.SetContainerWarePriceOverride(make_id('400'),'ore',true,925745)
          LOCAL=0
          local args,n=K.decode_call(pushed[1][2]:sub(3),S.ctx)
          local old=assert(K.encode_call(args,n,S.ctx)) -- plain numbers in a legacy recording
          KNOWN['925745']='13572469';KNOWN['925877']='abc12345'
          legacy=K.decode_call(old,S.ctx)
          order,count=K.decode_call(pushed[1][2]:sub(3),S.ctx)
          price=K.decode_call(pushed[2][2]:sub(3),S.ctx)
        """)
        self.assertEqual(g.legacy[2], 925745)
        self.assertEqual(g.count, 5)
        self.assertEqual([g.order[i] for i in range(2, 6)], [925877, 925745, False, True])
        self.assertEqual(g.price[4], 925745)

    def test_reject_invalid_or_unidentified_numeric_ships_without_rounding(self):
        for value in ("0", "-1", "925745.25", "2^53", "0/0", "math.huge"):
            self.assertEqual(self.order(ship=value), [])
        self.assertEqual(self.order("KNOWN['925745']=nil"), [])
        self.assertEqual(self.order("KNOWN['925745']='00000000'"), [])


class ExchangeMenuTests(unittest.TestCase):
    def test_the_exchange_menu_reads_its_wares_again_once_its_virtual_cargo_modes_landed(self):
        # the game of 7 Dec 2026: the ware exchange menu read its list before the replayed SetVirtualCargoMode had run
        # (X4 builds the list from the virtual cargo), so it listed nothing; it reads again once both modes landed
        lua, g = client(coop=True)
        lua.execute(r"""
          reads={};frames={};presents={};marks={}
          MENU={name='MapMenu',shown=true,contextMenuMode='trade',topRows={},selectedRows={},
            contextMenuData={wareexchange=true,currentShip=500ULL,component=400ULL,orders={},yoffset=100,waredatalist={}}}
          function MENU.initTradeContextData()
            env.SetVirtualCargoMode(make_id('500'),true,-1);env.SetVirtualCargoMode(make_id('400'),true,-1)
            reads[#reads+1]='init';MENU.contextMenuData.waredatalist={{ware='hullparts'},{ware='energycells'}};return 2,3
          end
          function MENU.updateTradeContextDimensions(w,i) MENU.tradeContext={width=800,shipheight=200,buttonheight=100} end
          function MENU.createContextFrame(w,h,x,y) frames[#frames+1]=tostring(w)..'x'..tostring(h)..'@'..tostring(y) end
          env.Menus={MENU}
          env.Helper={borderSize=2,viewHeight=1080,frameBorder=10}
          env.GetCurRealTime=function() return 1 end
          -- the session with this client's menus: the replay core's shared waits (X4LAN_UI_MENUS)
          S=X4LAN_UI_REPLAY_CORE.session({gate=gate,C=C,env=env,log=log,mask=1024,slot_ships=function() return SLOT_SHIPS end,
            own_slot=1,slots=2,menus=function() return env.Menus end})
          S.frame(48)
        """)
        g.S  # the session exists
        lua.execute(r"""
          LOCAL=1;env.SetVirtualCargoMode(make_id('500'),true,-1);env.SetVirtualCargoMode(make_id('400'),true,-1);LOCAL=0
          S.frame(49);before=#reads
        """)
        pushed = values(g.pushed)
        self.assertEqual(len(pushed), 2)
        self.assertEqual(g.before, 0)        # nothing landed yet: no read
        lua.execute(f"DUE={{[50]='1:{pushed[0][1]}:{pushed[0][2]}'}};S.frame(50);half=#reads")   # the frame applies what is due
        self.assertEqual(g.half, 0)          # the partner's mode is still on its way
        lua.execute(f"DUE={{[51]='1:{pushed[1][1]}:{pushed[1][2]}'}};S.frame(51);S.frame(52);S.frame(53)")
        self.assertEqual(values(g.reads), ['init'])                 # once
        self.assertEqual(values(g.frames), ['800x302@100'])
        self.assertEqual(len(values(g.pushed)), 2)                  # the read again sent no mode again
        calls = values(g.stock_calls)
        self.assertEqual(calls, ['SetVirtualCargoMode(id:500;true;-1)@player', 'SetVirtualCargoMode(id:400;true;-1)@player'])   # the applies only
        self.assertTrue(any('UI_TRADE_EXCHANGE_SHOWN tick=51 wares=0/2 ok=true' in x for x in values(g.logs)), values(g.logs))
        self.assertTrue(any('UI_MENUS_WAIT' in x and 'name=exchange state=done' in x for x in values(g.logs)), values(g.logs))
        # a menu with an amount set already is left as it is
        lua.execute(r"""
          MENU.contextMenuData={wareexchange=true,currentShip=500ULL,component=400ULL,orders={[1]=5},yoffset=100}
          LOCAL=1;env.SetVirtualCargoMode(make_id('500'),true,-1);LOCAL=0
        """)
        p2 = values(g.pushed)[-1]
        lua.execute(f"DUE={{[60]='1:{p2[1]}:{p2[2]}'}};S.frame(60)")
        self.assertEqual(values(g.reads), ['init'])

    # The plain trade mode (the game of 9 Dec 2026): the menu's ship cargo after trades is GetCargoAfterTradeOrders(ship),
    # which reads the virtual cargo of the same replayed SetVirtualCargoMode; read before the mode ran it was empty, so a
    # station's buy offer (the ship sells: a miner's ore) was never active. The menu reads again once the mode landed.
    TRADE_MENU = r"""
      reads={};frames={};VCARGO={}
      -- slots 3 and 8 have ships too (the trade family's apply asks for the slot's own ship); a second player ship 600
      SLOT_SHIPS['103']=3;SLOT_SHIPS['108']=8;KNOWN['103']='10310310';KNOWN['108']='10810810';KNOWN['600']='60606060'
      OWNERS['103']='player';OWNERS['108']='player';OWNERS['600']='player'
      local function stock_mode(ship,on) VCARGO[DEC(ship)]=on and true or nil end
      local record_mode=env.SetVirtualCargoMode
      env.SetVirtualCargoMode=function(ship,on,n) record_mode(ship,on,n);stock_mode(ship,on) end
      HOLD={['500']={ore=800},['600']={ore=300,silicon=400}}
      -- X4: without its second argument only the virtual cargo, empty while the ship has no mode
      env.GetCargoAfterTradeOrders=function(ship) local d=DEC(ship);return VCARGO[d] and HOLD[d] or {} end
      MENU={name='MapMenu',shown=true,contextMenuMode='trade',topRows={},selectedRows={},
        contextMenuData={currentShip=500ULL,component=300ULL,orders={},yoffset=100}}
      function MENU.initTradeContextData()   -- menu_map.lua: the mode, then the cargo read at once; the station buys ore
        local c=MENU.contextMenuData
        local ship=make_id(string.format('%.0f',tonumber(c.currentShip)))
        env.SetVirtualCargoMode(ship,true,-1)
        c.currentcargo=env.GetCargoAfterTradeOrders(ship)
        c.buyoffers={{ware='ore',active=c.currentcargo.ore~=nil}}
        reads[#reads+1]=DEC(ship)..':'..tostring(c.buyoffers[1].active);return 1,3
      end
      function MENU.updateTradeContextDimensions(w,i) MENU.tradeContext={width=800,shipheight=200,buttonheight=100} end
      function MENU.createContextFrame(w,h,x,y) frames[#frames+1]=tostring(w)..'x'..tostring(h)..'@'..tostring(y) end
      env.Menus={MENU}
      env.Helper={borderSize=2,viewHeight=1080,frameBorder=10}
      env.GetCurRealTime=function() return 1 end
    """

    def trade_menu(self, slot):
        lua, g = client(coop=True)
        lua.execute(self.TRADE_MENU)
        lua.execute(f"""
          S=X4LAN_UI_REPLAY_CORE.session({{gate=gate,C=C,env=env,log=log,mask=1024,slot_ships=function() return SLOT_SHIPS end,
            own_slot={slot},slots=8,menus=function() return env.Menus end}})
          S.frame(48)
          LOCAL=1;MENU.initTradeContextData();LOCAL=0   -- the person's open: the menu's own first read
          S.frame(49)
        """)
        return lua, g

    def land(self, lua, g, slot, tick, records):
        due = ';'.join(f'{slot}:{p[1]}:{p[2]}' for p in records)
        lua.execute(f"DUE={{[{tick}]='{due}'}};S.frame({tick});S.frame({tick + 1})")

    def test_the_trade_menu_reads_the_ships_cargo_again_once_its_mode_landed_for_every_slot(self):
        for slot in (1, 2, 3, 8):
            with self.subTest(slot=slot):
                lua, g = self.trade_menu(slot)
                pushed = values(g.pushed)
                self.assertEqual(len(pushed), 1)                      # the open's mode, captured: nothing ran here
                self.assertEqual(values(g.reads), ['500:false'])      # the open read an empty cargo: the sale greyed out
                self.land(lua, g, slot, 50, pushed)
                self.assertEqual(values(g.reads), ['500:false', '500:true'])   # read again: the ore sale is active
                self.assertEqual(values(g.frames), ['800x302@100'])
                self.assertEqual(len(values(g.pushed)), 1)            # the read again sent no mode again
                self.assertEqual(values(g.stock_calls), ['SetVirtualCargoMode(id:500;true;-1)@player'])   # the apply only
                self.assertTrue(any(f'UI_TRADE_EXCHANGE_SHOWN tick=50 wares=-1/-1 ok=true mode=trade cargo=0/1' in x
                                    for x in values(g.logs)), values(g.logs))
                lua.execute('S.frame(53);S.frame(54)')
                self.assertEqual(len(values(g.reads)), 2)             # once per open

    def test_the_trade_menu_reads_again_after_the_ship_dropdown_changes_the_ship(self):
        lua, g = self.trade_menu(3)
        self.land(lua, g, 3, 50, values(g.pushed))
        # menu_map.lua dropdownShip: the old ship's mode off, the new one's off, orders cleared, then the menu's read
        lua.execute(r"""
          LOCAL=1
          env.SetVirtualCargoMode(make_id('500'),false);env.SetVirtualCargoMode(make_id('600'),false)
          MENU.contextMenuData.currentShip=600ULL;MENU.contextMenuData.orders={}
          MENU.initTradeContextData()
          LOCAL=0
          S.frame(55)
        """)
        new = values(g.pushed)[1:]
        self.assertEqual(len(new), 3)
        self.assertEqual(values(g.reads)[-1], '600:false')
        self.land(lua, g, 3, 56, new)
        self.assertEqual(values(g.reads), ['500:false', '500:true', '600:false', '600:true'])

    def test_another_players_mode_and_a_set_amount_leave_the_trade_menu_as_it_is(self):
        lua, g = self.trade_menu(2)
        pushed = values(g.pushed)
        # the same record applied as slot 1's: not this client's own open
        self.land(lua, g, 1, 50, pushed)
        self.assertEqual(values(g.reads), ['500:false'])
        lua, g = self.trade_menu(2)
        lua.execute("MENU.contextMenuData.orders={[1]=-5}")   # the person set an amount before the mode landed
        self.land(lua, g, 2, 50, values(g.pushed))
        self.assertEqual(values(g.reads), ['500:false'])


INVENTORY_CORE = (ROOT/'tools/dev/native_gate_ui_inventory_core.lua').read_text(encoding='utf-8')

# X4's ware exchange as the trade menu meets it (mocked, after the reading of 9.00: GetWareExchangeTradeList 0x72e920,
# SetVirtualCargoMode 0x2b0e40, the sliders' virtual AddCargo / RemoveCargo): a container's virtual cargo exists while its
# mode is on (a copy of its cargo); the exchange list keeps ONE pair's offers per universe, made from both virtual cargos
# on every call: an offer is kept (same ID) while its amount stays above 0, else deleted; another pair deletes them all.
# The partner sells what it holds (a sell offer) and takes what the ship holds (a buy offer). Containers: the fleet
# ship 500 (the menu's ship), partners build storage 700, station 400, ship 600; slot ships 100/200/103/108.
EXCHANGE_WORLD = r'''
  SLOT_SHIPS['103']=3;SLOT_SHIPS['108']=8
  for _,d in ipairs({'103','108','600','700'}) do KNOWN[d]=string.format('%08x',tonumber(d)*7);OWNERS[d]='player' end
  KNOWN['500']='12121212';OWNERS['400']='player'
  REAL={['500']={hullparts=100,energycells=30},['700']={claytronics=50},['400']={hullparts=5,claytronics=20},['600']={claytronics=12}}
  VC={};LIVE={};CACHE={pair=nil,list={}};NEXT=9100
  local function copy(t) local o={};for k,v in pairs(t or {}) do o[k]=v end;return o end
  local record_mode,record_add,record_remove=env.SetVirtualCargoMode,nil,nil
  env.SetVirtualCargoMode=function(c,on,n) record_mode(c,on,n);VC[DEC(c)]=on and copy(REAL[DEC(c)]) or nil end
  env.AddCargo=function(c,ware,n,virtual)
    local v=virtual and VC[DEC(c)];if not v then return 0 end
    v[ware]=(v[ware] or 0)+n;return n end
  env.RemoveCargo=function(c,ware,n,virtual)
    local v=virtual and VC[DEC(c)];if v then v[ware]=(v[ware] or 0)-n end end
  env.AddAmmo=function() return 0 end;env.RemoveAmmo=function() end
  env.GetWareExchangeTradeList=function(a,b)
    local pair=DEC(a)..'/'..DEC(b)
    if CACHE.pair~=pair then for _,o in ipairs(CACHE.list) do LIVE[o.id]=nil end;CACHE={pair=pair,list={}} end
    local old,new,va,vb={},{},VC[DEC(a)] or {},VC[DEC(b)] or {}
    for _,o in ipairs(CACHE.list) do old[o.kind..':'..o.ware]=o end
    local wares={};for w in pairs(va) do wares[w]=true end;for w in pairs(vb) do wares[w]=true end
    local sorted={};for w in pairs(wares) do sorted[#sorted+1]=w end;table.sort(sorted)
    for _,w in ipairs(sorted) do
      for _,kind in ipairs({'buy','sell'}) do
        local amount=kind=='buy' and (va[w] or 0) or (vb[w] or 0)
        if amount>0 then
          local o=old[kind..':'..w]
          if o then old[kind..':'..w]=nil else NEXT=NEXT+1;o={id=tostring(NEXT),kind=kind,ware=w,partner=DEC(b)};LIVE[o.id]=o end
          o.amount=amount;new[#new+1]=o
        end
      end
    end
    for _,o in pairs(old) do LIVE[o.id]=nil end
    CACHE.list=new
    local out={}
    for i,o in ipairs(new) do out[i]={id=make_id(o.id),ware=o.ware,isbuyoffer=o.kind=='buy',isselloffer=o.kind=='sell',amount=o.amount} end
    return out
  end
  local station_data=env.GetTradeData
  env.GetTradeData=function(offer)
    local o=LIVE[ids[offer]]
    if o then return {station=make_id(o.partner),ware=o.ware} end
    return station_data(offer)
  end
  function exchange_session(slot)
    S=X4LAN_UI_REPLAY_CORE.session({gate=gate,C=C,env=env,log=log,mask=1024+524288,slot_ships=function() return SLOT_SHIPS end,
      own_slot=slot,slots=8})
    I=X4LAN_UI_INVENTORY_CORE.session({gate=gate,C=C,ffi=ffi,env=env,log=log,replay=S,own_slot=slot,trade=true,menus=function() return {} end})
    S.inventory=I
    return S
  end
  -- the stock slider (menu_map.lua slidercellShipCargo) in the exchange mode: AMOUNT of WARE from the ship to the partner
  -- (its buy offer), negative: from the partner to the ship (its sell offer); the orders table as the menu keeps it
  function slide(ship,partner,list,ware,amount)
    local kind=amount>0 and 'isbuyoffer' or 'isselloffer'
    for _,o in ipairs(list) do if o.ware==ware and o[kind] then ORDERS[#ORDERS+1]={id=o.id,amount=amount} end end
    if amount>0 then local got=env.AddCargo(make_id(partner),ware,amount,true);env.RemoveCargo(make_id(ship),ware,got,true)
    else local got=env.AddCargo(make_id(ship),ware,-amount,true);env.RemoveCargo(make_id(partner),ware,got,true) end
  end
  -- the stock Confirm (buttonConfirmTrade, not immediate) and the menu's close
  function confirm(ship,partner)
    for _,o in ipairs(ORDERS) do if o.amount>0 then env.AddTradeToShipQueue(env.ConvertStringToLuaID(ids[o.id]),env.ConvertStringTo64Bit(ship),o.amount,false) end end
    for _,o in ipairs(ORDERS) do if o.amount<0 then env.AddTradeToShipQueue(env.ConvertStringToLuaID(ids[o.id]),env.ConvertStringTo64Bit(ship),-o.amount,false) end end
    env.SetVirtualCargoMode(make_id(ship),false);env.SetVirtualCargoMode(make_id(partner),false)
  end
'''


class ExchangeConfirmTests(unittest.TestCase):
    """The ware exchange's Confirm (the game of 9 Dec 2026: player 2's exchanges and player 1's transfer with a build
    storage queued nothing: UI_REPLAY_REFUSED AddTradeToShipQueue offer_unlisted). Client k opens the exchange between
    its fleet ship and a partner, moves wares with the menu's sliders, confirms; every client applies."""

    def world(self):
        lua, g = client(coop=True)
        lua.execute(INVENTORY_CORE)
        lua.execute(EXCHANGE_WORLD)
        return lua, g

    def exchange(self, slot, partner, moves):
        """Client `slot`'s exchange with `partner`; `moves` = [(ware, amount)]. The events it sent, its client."""
        lua, g = self.world()
        lua.execute(f"exchange_session({slot});ORDERS={{}};LOCAL=1;"
                    f"env.SetVirtualCargoMode(make_id('500'),true,-1);env.SetVirtualCargoMode(make_id('{partner}'),true,-1);LOCAL=0")
        opened = values(g.pushed)
        self.assertEqual(len(opened), 2)
        due = ';'.join(f'{slot}:{p[1]}:{p[2]}' for p in opened)
        lua.execute(f"DUE={{[50]='{due}'}};S.apply(50)")                    # the modes land here: the menu lists
        lua.execute(f"LIST=env.GetWareExchangeTradeList(make_id('500'),make_id('{partner}'))")
        self.assertTrue(lua.eval('#LIST') > 0)
        lua.execute('LOCAL=1')
        for ware, amount in moves:
            lua.execute(f"slide('500','{partner}',LIST,'{ware}',{amount})")
        lua.execute(f"confirm('500','{partner}');LOCAL=0")
        return values(g.pushed)[2:], lua, g

    def applied(self, lua, g, slot, events, tick=60):
        before = len(values(g.stock_calls))
        due = ';'.join(f'{slot}:{p[1]}:{p[2]}' for p in events)
        lua.execute(f"DUE={{[{tick}]='{due}'}};S.apply({tick})")
        out = []
        for call in values(g.stock_calls)[before:]:
            m = re.match(r'AddTradeToShipQueue\(id:(\d+);id:500;(\d+);false\)', call)
            if m:
                offer = g.LIVE[m.group(1)]
                out.append('%s %s %s from %s' % (offer.kind, offer.ware, m.group(2), offer.partner) if offer else 'gone ' + m.group(1))
        return out

    def test_a_confirm_after_the_sliders_moved_a_ware_out_whole_is_sent_and_runs_the_same_everywhere(self):
        for slot in (1, 2, 3, 8):
            for partner, moves, want in (
                    ('700', [('hullparts', 100)], ['buy hullparts 100 from 700']),            # all of it into the build storage
                    ('700', [('claytronics', -50)], ['sell claytronics 50 from 700']),        # all of it out of the build storage
                    ('400', [('hullparts', 100), ('claytronics', -20)], ['buy hullparts 100 from 400', 'sell claytronics 20 from 400']),
                    ('600', [('energycells', 30), ('claytronics', -5)], ['buy energycells 30 from 600', 'sell claytronics 5 from 600'])):
                with self.subTest(slot=slot, partner=partner, moves=moves):
                    events, lua, g = self.exchange(slot, partner, moves)
                    refused = [x for x in values(g.logs) if 'UI_REPLAY_REFUSED' in x]
                    self.assertEqual(refused, [])
                    trades = [e for e in events if e[2].startswith('01')]
                    self.assertEqual(len(trades), len(moves))                     # every order of the Confirm was sent
                    self.assertTrue(any('UI_TRADE_PLAN_UNDONE' in x and 'calls=%d/%d' % (2 * len(moves), 2 * len(moves)) in x
                                        for x in values(g.logs)), values(g.logs))
                    # the acting client and another one, whose planning copy no slider touched, apply the same
                    here = self.applied(lua, g, slot, events)
                    other, h = self.world()
                    other.execute(f"exchange_session({1 if slot != 1 else 2})")
                    opened = ';'.join(f'{slot}:{p[1]}:{p[2]}' for p in values(g.pushed)[:2])
                    other.execute(f"DUE={{[50]='{opened}'}};S.apply(50)")
                    there = self.applied(other, h, slot, events)
                    self.assertEqual(sorted(here), sorted(want))
                    self.assertEqual(sorted(there), sorted(want))

    def test_a_part_moved_and_the_ledger_starts_again_with_every_mode(self):
        events, lua, g = self.exchange(2, '700', [('hullparts', 40)])
        self.assertEqual(self.applied(lua, g, 2, events), ['buy hullparts 40 from 700'])
        # a slider change of an earlier open is not taken back by a later Confirm: each mode the menu sends empties the ledger
        lua.execute("LOCAL=1;env.AddCargo(make_id('500'),'hullparts',5,true);env.SetVirtualCargoMode(make_id('500'),true,-1);LOCAL=0")
        self.assertIsNone(lua.eval('S.plan_ledger'))
        self.assertEqual(lua.eval('X4LAN_UI_TRADE.plan_undo(S,log)'), 0)

    def open_together(self, own, orders):
        """Each sender captures its own real slider, Confirm and both mode closes."""
        opens, confirms = [], {}
        for slot, partner, amount in orders:
            events, _, sender = self.exchange(slot, partner, [('energycells', amount)])
            self.assertEqual(len(events), 3)
            opens.extend(f'{slot}:{e[1]}:{e[2]}' for e in values(sender.pushed)[:2])
            confirms[slot] = [f'{slot}:{e[1]}:{e[2]}' for e in events]
        lua, g = self.world()
        lua.execute(f"own={own}")
        lua.execute('''
          -- The native trade scope refuses calls outside S.apply's replay phase.
          local scope=gate.ui_trade_scope
          gate.ui_trade_scope=function(k)
            if BYPASS~=1 then return -1 end
            return scope(k)
          end
          S=X4LAN_UI_REPLAY_CORE.session({gate=gate,C=C,env=env,log=log,mask=1024,coop=true,
            own_slot=own,slots=8,slot_ships=function() return SLOT_SHIPS end,
            notify=function(text) NOTES[#NOTES+1]=text end})
          function play(t,rows) DUE={[t]=rows};S.apply(t) end
        ''')
        g.play(50, ';'.join(opens))
        return lua, g, confirms

    def test_trade_receipt_keeps_opposite_acceptances_after_the_tick_and_counters_agree(self):
        # Both accept the first exchange. Only one accepts A's next four, the
        # other accepts B's three. The two counters match again after step 192.
        def replay(own, limits):
            lua, g, orders = self.open_together(own, [(3, '400', 4), (1, '600', 4), (8, '700', 3)])
            lua.execute('n=0;gate.sha256=function(s) n=n+1;return X4LAN_SHA256.digest(s) end')
            self.assertNotIn('UIORDER_1:', g.S.frame(139))
            receipts = {}
            for tick, who, limit in zip((140, 177, 192), (3, 1, 8), (10, *limits)):
                lua.execute(f"VC['500'].energycells={limit}")
                g.play(tick, ';'.join(orders[who]))
                receipts[tick] = g.S.trade.order_state()
            counters = (g.S.trade.applied, g.S.trade.skipped)
            for tick in (195, 235, 240, 99999):
                receipts[tick] = g.S.frame(tick)
                self.assertIn('|UIORDER_1:'+receipts[192][3:], receipts[tick])
            self.assertEqual(g.n, 3)  # one update per order, none for idle frames or mode changes
            return counters, receipts
        left, a = replay(1, (6, 2))
        right, b = replay(8, (3, 6))
        self.assertEqual(left, right)
        self.assertEqual(left[1], 1)
        self.assertEqual(a[140], b[140])
        for tick in (177, 192, 195, 235, 240, 99999):
            self.assertNotEqual(a[tick], b[tick], tick)

    def test_trade_receipt_uses_portable_order_and_outcome_instead_of_local_offer_number(self):
        def play(own=1, slot=1, partner='600', amount=4, result='nil'):
            lua, g, clicks = self.open_together(own, [(slot, partner, amount)])
            lua.execute(f'''
              NEXT={9100+own*100}
              local stock=S.stock.AddTradeToShipQueue
              S.stock.AddTradeToShipQueue=function(...) stock(...);return {result} end
            ''')
            g.play(177, ';'.join(clicks[slot]))
            call, = [s for s in values(g.stock_calls) if s.startswith('AddTradeToShipQueue(')]
            payload, = [event.split(':')[2] for event in clicks[slot] if event.startswith(f'{slot}:88:01')]
            verdict = 'declined' if result == 'false' else 'applied'
            raw = f'UIORDER_1::177:{slot}:{payload}:{verdict}'.encode('ascii')
            self.assertEqual(g.S.trade.order_state(), 'v1:' + hashlib.sha256(raw).hexdigest())
            return g.S.trade.order_state(), call
        receipt, local = play()
        other, remote = play(own=8, result='9302')
        self.assertNotEqual(local, remote)
        self.assertEqual(receipt, other)
        for args in (dict(partner='700'), dict(amount=3), dict(slot=3), dict(result='false')):
            self.assertNotEqual(receipt, play(**args)[0], args)

    def test_order_receipt_resumes_exactly_on_join_and_resets_in_a_new_session(self):
        lua, g, actions = self.open_together(1, [(1, '600', 4), (2, '700', 3)])
        g.play(177, ';'.join(actions[1]))
        saved = g.S.trade.order_state()
        self.assertRegex(saved, '^v1:[a-f0-9]{64}$')
        other, h, later = self.open_together(2, [(2, '700', 3)])
        self.assertEqual(h.S.trade.order_state(), 'v1:')
        other.globals().saved = saved
        other.execute('S.trade.order_restore(saved);assert(not pcall(S.trade.order_restore,saved.."a"))')
        self.assertEqual(h.S.trade.order_state(), saved)
        g.play(192, ';'.join(actions[2]))
        h.play(192, ';'.join(later[2]))
        self.assertNotEqual(saved, g.S.trade.order_state())
        self.assertEqual(g.S.trade.order_state(), h.S.trade.order_state())
        lua.execute('S=trade_session(1,{coop=false})')
        self.assertIsNone(g.S.trade.order_state)
        self.assertNotIn('UIORDER_1:', g.S.frame(193))

    def test_shared_hold_stays_open_until_last_close_and_honours_the_remaining_offer(self):
        for units in (10, 11):
            for own in (1, 2):
                with self.subTest(units=units, own=own):
                    lua, g, clicks = self.open_together(own, [(1, '600', 20), (2, '700', units)])
                    g.play(60, ';'.join(clicks[1]+clicks[2]))
                    orders = [c for c in values(g.stock_calls) if c.startswith('AddTradeToShipQueue(')]
                    self.assertEqual(len(orders), 2 if units == 10 else 1)
                    self.assertEqual(sum('cargo_reserved' in line for line in values(g.logs)), int(units == 11))
                    self.assertNotIn('offer_changed', str(values(g.logs)))
                    self.assertEqual(len(values(g.NOTES)), int(units == 11 and own == 2))
                    self.assertTrue(lua.eval('next(VC)==nil'))

    def test_three_dialogs_on_one_ship_can_close_out_of_order_or_cancel(self):
        lua, g, clicks = self.open_together(8, [(1, '600', 20), (3, '400', 5), (8, '700', 5)])
        # A cancelled menu and a duplicate close affect only their own two holds.
        close = clicks[3][1:]
        g.play(52, ';'.join(close+close))
        self.assertTrue(lua.eval("VC['500'] and VC['600'] and VC['700'] and not VC['400']"))
        g.play(53, ';'.join(clicks[8]))
        self.assertTrue(lua.eval("VC['500'] and VC['600'] and not VC['700']"))
        g.play(54, ';'.join(clicks[1]))
        self.assertEqual(sum(s.startswith('AddTradeToShipQueue(') for s in values(g.stock_calls)), 2)
        self.assertTrue(lua.eval('next(VC)==nil'))

    def test_unconfirmed_preview_cannot_change_a_peers_booking_or_lose_the_second_click(self):
        # A's booking is already on the way when B selects a quantity on the same hold.
        # Only B has a local slider. Switching partners evicts B's original X4 offer ID.
        for amount in (10, 11):
            for own in (1, 2):
                with self.subTest(amount=amount, own=own):
                    lua, g, clicks = self.open_together(own, [(1, '600', 20), (2, '700', amount)])
                    if own == 2:
                        lua.execute('''
                          S.inventory=X4LAN_UI_INVENTORY_CORE.session({gate=gate,C=C,ffi=ffi,env=env,log=log,
                            replay=S,own_slot=own,trade=true,menus=function() return {} end})
                          ORDERS={};LOCAL=1
                          LIST=env.GetWareExchangeTradeList(make_id('500'),make_id('700'))
                          slide('500','700',LIST,'energycells',%d)
                          LOCAL=0
                        ''' % amount)
                        self.assertEqual(lua.eval("VC['500'].energycells"), 30-amount)
                    g.play(60, ';'.join(clicks[1]))
                    self.assertEqual(g.BYPASS, 0)
                    self.assertNotIn('no_faction', str(values(g.logs)))
                    orders = [c for c in values(g.stock_calls) if c.startswith('AddTradeToShipQueue(')]
                    self.assertEqual(len(orders), 1)
                    self.assertEqual(lua.eval("X4LAN_UI_REPLAY_CORE.remaining(S.trade.reserved,'500:energycells',60,60)"), 10)
                    self.assertEqual(values(g.NOTES), [])
                    if own == 2:
                        lua.execute("LOCAL=1;confirm('500','700');LOCAL=0")
                        self.assertEqual([f'2:{e[1]}:{e[2]}' for e in values(g.pushed)], clicks[2])

    def test_local_cancel_removes_the_preview_before_its_close_is_delivered(self):
        lua, g, clicks = self.open_together(2, [(1, '600', 20), (2, '700', 11)])
        lua.execute('''
          S.inventory=X4LAN_UI_INVENTORY_CORE.session({gate=gate,C=C,ffi=ffi,env=env,log=log,
            replay=S,own_slot=own,trade=true,menus=function() return {} end})
          ORDERS={};LOCAL=1
          LIST=env.GetWareExchangeTradeList(make_id('500'),make_id('700'))
          slide('500','700',LIST,'energycells',11)
          env.SetVirtualCargoMode(make_id('500'),false)
          env.SetVirtualCargoMode(make_id('700'),false)
          LOCAL=0
        ''')
        self.assertEqual(g.BYPASS, 0)
        self.assertEqual(lua.eval("VC['500'].energycells"), 30)
        self.assertEqual(lua.eval("VC['700'].energycells"), 0)
        self.assertIsNone(g.S.trade.shown_exchange)
        self.assertEqual([f'2:{e[1]}:{e[2]}' for e in values(g.pushed)], clicks[2][1:])
        g.play(60, ';'.join(clicks[1]))
        self.assertEqual(sum(s.startswith('AddTradeToShipQueue(') for s in values(g.stock_calls)), 1)
        g.play(61, ';'.join(clicks[2][1:]))
        self.assertTrue(lua.eval('next(VC)==nil and next(S.trade.planning)==nil'))

    def test_two_pilots_reserve_only_the_available_stock(self):
        # Two different ships see the same offer. As in X4 the other planning copy is still full.
        for stock, late, expected in ((1, False, 1), (2, False, 2), (1, True, 1)):
            for own in (1, 2):
                with self.subTest(stock=stock, late=late, own=own):
                    lua, g = self.world()
                    lua.execute(f"stock={stock};own={own};late={str(late).lower()}")
                    lua.execute('''
                      S=X4LAN_UI_REPLAY_CORE.session({gate=gate,C=C,env=env,log=log,mask=1024,coop=true,
                        own_slot=own,slots=2,slot_ships=function() return SLOT_SHIPS end,
                        notify=function(text) NOTES[#NOTES+1]=text end})
                      VC={['500']={},['400']={},['600']={energycells=stock}}
                      LOCAL=1
                      for _,ship in ipairs({'500','400'}) do
                       local list=env.GetWareExchangeTradeList(make_id(ship),make_id('600'))
                       env.AddTradeToShipQueue(list[1].id,env.ConvertStringTo64Bit(ship),1,false)
                      end
                      LOCAL=0
                      local function section(t,h) return string.format('01%02x000158%02x',t,#h/2)..h end
                      local a,b=pushed[1][2],pushed[2][2]
                      local wire=S.section()
                      wire.apply(50,{section(47,a),not late and section(47,b) or ''})
                      DUE={[50]='1:88:'..a..(late and '' or ';2:88:'..b)}
                      S.apply(50)
                      if late then
                       wire.apply(51,{'',section(48,b)})
                       DUE[51]='2:88:'..b;S.apply(51)
                      end
                    ''')
                    self.assertEqual(len(values(g.stock_calls)), expected)
                    self.assertEqual(len(values(g.NOTES)), int(own == 2 and expected == 1))
                    self.assertEqual(sum('cargo_reserved' in line for line in values(g.logs)), 2-expected)

    def test_overlapping_exchanges_share_the_offered_remainder_in_both_directions(self):
        # Ten in the hold, six left after planned trades. The quote may also shrink in transit.
        for remaining, expected, notices in ((6, [('500', '4'), ('400', '2'), ('400', '1')], (0, 1)),
                                             (3, [('600', '3'), ('400', '1')], (1, 1))):
            for own in (1, 2):
                with self.subTest(remaining=remaining, own=own):
                    lua, g = self.world()
                    g.own, g.remaining = own, remaining
                    lua.execute('''
                      local data=env.GetComponentData
                      REAL['600']={energycells=10,claytronics=1}
                      env.GetComponentData=function(id,key)
                        if key=='cargo' then return REAL[DEC(id)] end
                        return data(id,key)
                      end
                      S=trade_session(own,{coop=true})
                      VC={['500']={},['400']={},['600']={energycells=6,claytronics=1}}
                      local function move(ship,partner,ware,n)
                        for _,row in ipairs(env.GetWareExchangeTradeList(make_id(ship),make_id(partner))) do
                          if row.ware==ware then
                            env.AddTradeToShipQueue(row.id,env.ConvertStringTo64Bit(ship),n,false)
                          end
                        end
                      end
                      LOCAL=1
                      move('500','600','energycells',4)
                      move('600','400','energycells',3)
                      move('400','600','energycells',2)
                      move('400','600','claytronics',1)
                      LOCAL=0
                      VC['600'].energycells=remaining
                      local wire=S.section()
                      local function step(t,a,b)
                        local rows,due={'',''},{}
                        for slot,i in ipairs({a,b}) do
                          if i then
                            local h=pushed[i][2]
                            rows[slot]=string.format('01%02x000158%02x',t-4,#h/2)..h
                            due[#due+1]=slot..':88:'..h
                          end
                        end
                        wire.apply(t,rows)
                        DUE={[t]=table.concat(due,';')}
                        S.apply(t)
                      end
                      step(50,1,2)
                      step(51,false,3)
                      step(52,false,4)
                    ''')
                    self.assertEqual([re.search(r';id:(\d+);(\d+);', call).groups()
                                      for call in values(g.stock_calls)], expected)
                    self.assertEqual(sum('cargo_reserved' in line for line in values(g.logs)), 4-len(expected))
                    self.assertEqual(len(values(g.NOTES)), notices[own-1])

    def test_a_scripted_exchange_without_sliders_is_as_before(self):
        events, lua, g = self.exchange(3, '700', [])
        self.assertEqual(events[-2:][0][2][:2], '0b')                            # only the close's modes
        self.assertFalse(any('UI_TRADE_PLAN_UNDONE' in x for x in values(g.logs)))
        lua.execute("LOCAL=1;env.AddTradeToShipQueue(LIST[1].id,env.ConvertStringTo64Bit('500'),10,false);LOCAL=0")
        self.assertEqual([x for x in values(g.logs) if 'UI_REPLAY_REFUSED' in x], [])


class OperatingBudgetTests(unittest.TestCase):
    """The logical overview fixes a target. Map/account transfers remain relative."""

    WORLD = r"""
      BAL={['300']=0,['400']=500}; MIN={['300']=17}; MAX={['300']=19}; WALLET=39386122
      SLOT_SHIPS['103']=3;SLOT_SHIPS['108']=8;OWNERS['103']='player';OWNERS['108']='player'
      gate.ui_trade_money=function() return WALLET*100 end
      C.IsComponentClass=function(id,class) return class=='station' and BAL[DEC(id)]~=nil end
      local get=env.GetComponentData
      env.GetComponentData=function(id,key,...)
        local d=DEC(id)
        if key=='money' then return BAL[d],OWNERS[d]=='player' end
        return get(id,key,...)
      end
      local function move(amount,id)
        if DECLINE then return false end
        local d=DEC(id)
        BAL[d]=BAL[d]+amount;WALLET=WALLET-amount
        stock_calls[#stock_calls+1]='move:'..d..':'..amount
      end
      env.TransferPlayerMoneyTo=move
      env.TransferMoneyToPlayer=function(amount,id) return move(-amount,id) end
      env.SetMaxBudget=function(id,amount) MAX[DEC(id)]=amount;stock_calls[#stock_calls+1]='max:'..DEC(id) end
      env.SetMinBudget=function(id,amount) MIN[DEC(id)]=amount;stock_calls[#stock_calls+1]='min:'..DEC(id) end
      M={name='StationOverviewMenu',containerid=make_id('300')}
      local function set(target)
        local id=M.containerid
        local change=target-env.GetComponentData(id,'money')
        env.SetMaxBudget(id,target*3/2)
        if BROKEN then error('interrupted') end
        env.SetMinBudget(OTHER or id,target)
        if change>0 then env.TransferPlayerMoneyTo(change,id) else env.TransferMoneyToPlayer(-change,id) end
        if EXTRA then env.SetMaxBudget(id,target*2) end
        M.newAccountValue=nil
      end
      function M.buttonAccountConfirm() if M.newAccountValue then set(M.newAccountValue) end end
      function M.buttonAccountToEstimate() set(ESTIMATE) end
      function press(target,id)
        LOCAL=1;M.containerid=make_id(id or '300');M.newAccountValue=target
        if target then M.buttonAccountConfirm() else M.buttonAccountToEstimate() end
        LOCAL=0
      end
      function land(t,...)
        local parts={}
        for _,v in ipairs({...}) do
          local event=pushed[v[2]]
          parts[#parts+1]=v[1]..':'..event[1]..':'..event[2]
        end
        DUE={[t]=table.concat(parts,';')};S.apply(t)
      end
      function arm(own,coop)
        S=X4LAN_UI_REPLAY_CORE.session{gate=gate,C=C,env=env,log=log,mask=1024,slot_ships=function() return SLOT_SHIPS end,
          own_slot=own,slots=8,coop=coop,menus=function() return env.Menus end,
          notify=function(text) NOTES[#NOTES+1]=text end,say=function(kind,text) SAID[#SAID+1]=text end}
      end
    """

    def world(self, own=1):
        lua, g = client(True)
        lua.execute(self.WORLD)
        lua.execute(f"arm({own},true);env.Menus={{M}};S.frame(1)")
        return lua, g

    def test_delayed_old_overview_cannot_overwrite_either_limit_then_same_delta_is_valid(self):
        for own in (1, 2):
            lua, g = self.world(own)
            lua.execute("press(100000);press(200000)")
            self.assertEqual(values(g.stock_calls), [])
            self.assertEqual([(x[1], x[2][:4]) for x in values(g.pushed)], [(88, '09ff')]*2)
            lua.execute("land(97,{2,1});land(100,{1,2})")
            self.assertEqual((g.BAL['300'], g.MIN['300'], g.MAX['300'], g.WALLET), (100000, 100000, 150000, 39286122))
            self.assertEqual(len(values(g.stock_calls)), 3)
            self.assertEqual(len(values(g.NOTES)), int(own == 1))
            self.assertEqual(len(values(g.SAID)), int(own == 1))
            if own == 1:
                self.assertIn('station balance changed', g.NOTES[1])
            lua.execute("press(200000);land(111,{1,3})")
            self.assertEqual((g.BAL['300'], g.MIN['300'], g.MAX['300'], g.WALLET), (200000, 200000, 300000, 39186122))
            self.assertEqual((g.S.trade.captured, g.S.trade.applied, g.S.trade.skipped), (3, 2, 1))
            self.assertEqual([x for x in values(g.logs) if x.startswith('UI_REPLAY_APPLIED ')], [
                'UI_REPLAY_APPLIED tick=97 slot=2 op=88 result=applied what=SetMaxBudget budget_set station=300 before=0 target=100000',
                'UI_REPLAY_APPLIED tick=100 slot=1 op=88 result=refused what=SetMaxBudget budget_changed station=300 before=0 target=200000 current=100000',
                'UI_REPLAY_APPLIED tick=111 slot=1 op=88 result=applied what=SetMaxBudget budget_set station=300 before=100000 target=200000'])

    def test_same_step_competition_and_long_delay_include_other_stations_estimates_and_withdrawals(self):
        for own in (1, 2, 3, 8):
            lua, g = self.world(own)
            lua.execute("""
                BAL['300']=400;press(200);press(200);press(500);ESTIMATE=300;press(nil,'400');press(50)
                land(101,{1,1},{2,2},{3,3},{8,4})
                land(50001,{8,5})
            """)
            self.assertEqual(values(g.results), ['101:1', '101:0', '101:0', '101:1', '50001:0'])
            self.assertEqual((g.BAL['300'], g.MIN['300'], g.MAX['300']), (200, 200, 300))
            self.assertEqual((g.BAL['400'], g.MIN['400'], g.MAX['400']), (300, 300, 450))
            self.assertEqual(g.WALLET, 39386522)
            self.assertEqual(len(values(g.NOTES)), int(own != 1))
            self.assertEqual(sum('budget_reached' in x for x in values(g.logs)), 1)
            self.assertEqual(sum('budget_changed' in x for x in values(g.logs)), 2)
            # Even after a long delay a quote which still matches may be applied.
            lua.execute("press(0);land(90001,{8,6})")
            self.assertEqual((g.BAL['300'], g.MIN['300'], g.MAX['300']), (0, 0, 0))

    def test_click_reads_balance_afresh_and_zero_delta_can_still_set_limits(self):
        lua, g = self.world()
        lua.execute("""
            M.newAccountValue=150;BAL['300']=149.99;WALLET=0.01
            LOCAL=1;M.buttonAccountConfirm();LOCAL=0;land(70,{1,1})
            BAL['300']=77.01;ESTIMATE=77.01;press(nil);land(71,{1,2})
        """)
        self.assertEqual(values(g.results), ['70:1', '71:1'])
        self.assertEqual((g.BAL['300'], g.MIN['300'], g.MAX['300'], g.WALLET), (77.01, 77.01, 77.01*3/2, 0))
        self.assertEqual([x for x in values(g.stock_calls) if x.startswith('move:')], ['move:300:0.01'])
        self.assertIn('before=149.99 target=150', '\n'.join(values(g.logs)))

    def test_portable_reference_and_one_shared_wallet_across_two_stations(self):
        source, sender = self.world(2)
        source.execute("WALLET=100;press(60);press(560,'400')")
        for own in (1, 2):
            lua, g = self.world(own)
            g.a, g.b = sender.pushed[1][2], sender.pushed[2][2]
            lua.execute("""
                WALLET=100
                -- A late joiner's game has a different runtime ID for the first station.
                local resolve=gate.ui_replay_resolve
                gate.ui_replay_resolve=function(ref)
                  if ref:sub(17)=='55667788' then return '700' end
                  return resolve(ref)
                end
                BAL['700']=0;OWNERS['700']='player'
                MIN['400']=70;MAX['400']=105
                local function section(h) return string.format('012f000158%02x',#h/2)..h end
                assert(S.section().apply(50,{section(a),section(b)})=='ui=2')
                DUE={[50]='1:88:'..a..';2:88:'..b};S.apply(50)
            """)
            self.assertEqual(values(g.results), ['50:1', '50:0'])
            self.assertEqual((g.BAL['300'], g.BAL['700'], g.MIN['700'], g.MAX['700']), (0, 60, 60, 90))
            self.assertEqual((g.WALLET, g.BAL['400'], g.MIN['400'], g.MAX['400']), (40, 500, 70, 105))
            self.assertEqual((len(values(g.NOTES)), len(values(g.SAID))), (int(own == 2),)*2)
            self.assertTrue(any('insufficient_funds source=company' in line for line in values(g.logs)))

    def test_unavailable_money_identity_or_functions_leave_the_whole_click_unapplied(self):
        for change in ("WALLET=99.99", "OWNERS['300']='argon'", "KNOWN['300']=nil", "BAL['300']=nil",
                       "DECLINE=true", "S.stock.SetMinBudget=nil", "S.stock.SetMaxBudget=nil", "WALLET=0/0",
                       "C.IsComponentClass=function() return false end", "S.stock.TransferPlayerMoneyTo=function() end",
                       "gate.ui_trade_scope=function() return -1 end", "gate.ui_trade_money=function() return nil end"):
            with self.subTest(change=change):
                lua, g = self.world()
                lua.execute(f"press(100);{change};land(101,{{1,1}})")
                self.assertEqual(values(g.results), ['101:0'])
                self.assertEqual(values(g.stock_calls), [])
                self.assertEqual((g.MIN['300'], g.MAX['300']), (17, 19))
                self.assertEqual(len(values(g.NOTES)), 1)
                self.assertEqual(len(values(g.SAID)), 1)

    def test_send_refusal_and_unexpected_stock_error_are_never_reported_as_success(self):
        lua, g = self.world()
        lua.execute("PUSH_RESULT=0;press(250);PUSH_RESULT=nil")
        self.assertEqual((g.S.trade.captured, g.S.trade.refused), (0, 1))
        self.assertEqual(values(g.stock_calls), [])
        self.assertEqual(len(values(g.NOTES)), 1)
        lua.execute("press(250);S.stock.SetMaxBudget=function() error('engine failure') end;land(51,{1,2})")
        self.assertEqual(g.FAILED, 'ui_budget_apply')
        self.assertEqual(values(g.results), ['51:0'])
        self.assertIn('could not complete', g.NOTES[2])

    def test_malformed_confirmation_cannot_fall_back_to_a_single_setter(self):
        lua, g = self.world()
        lua.execute("""
            local id=make_id('300')
            local function send(marker,...)
              local hex=X4LAN_UI_REPLAY_CORE.encode_call({...},select('#',...),S.ctx)
              pushed[#pushed+1]={88,'09'..marker..hex}
              land(100+#pushed,{1,#pushed})
            end
            send('ff',id,150)
            send('',id,150,100,0,100)
            send('ff',id,150,100,0,100,0)
            send('ff',id,149,100,0,100)
            send('ff',id,150,100,0,99)
            send('ff',id,150,100,0,-100)
            send('ff',id,-15,-10,0,-10)
            send('ff',id,0.0015,0.001,0,0.001)
            send('ff',300,150,100,0,100)
            send('ff',id,1.5e20,1e20,0,1e20)
            press(100)
            pushed[#pushed][2]=pushed[#pushed][2]:sub(1,-3)
            land(150,{1,#pushed})
        """)
        self.assertEqual(values(g.stock_calls), [])
        self.assertEqual(g.S.trade.skipped, 11)
        self.assertEqual(g.FAILED, 'ui_lua_decode')

    def test_partial_click_and_wrong_station_send_nothing_and_relative_transfers_are_unchanged(self):
        lua, g = self.world()
        lua.execute("""
            BROKEN=true;assert(not pcall(press,100));BROKEN=nil;LOCAL=0
            OTHER=make_id('400');press(100);OTHER=nil
            EXTRA=true;press(100);EXTRA=nil
            arm(1,true)
            LOCAL=1;local id=make_id('300')
            env.SetMaxBudget(id,150);env.SetMinBudget(id,100);env.TransferPlayerMoneyTo(100,id)
            LOCAL=0;BAL['300']=50;land(50,{1,1},{1,2},{1,3})
        """)
        self.assertEqual([x[2][:4] for x in values(g.pushed)], ['0902', '0802', '0202'])
        self.assertEqual(g.BAL['300'], 150)
        self.assertIsNone(lua.eval('env.X4LAN_RESTRICTED_INSIDE'))
        lua.execute("arm(1,false);press(200)")
        self.assertEqual([x[2][:4] for x in values(g.pushed)[3:]], ['0902', '0802', '0202'])


class ApplyTests(unittest.TestCase):
    def test_two_identical_purchases_are_distinct_but_retransmission_does_not_restore_clicks(self):
        lua, g = client(coop=True)
        lua.execute('''
          local initial=env.GetTradeList
          env.GetTradeList=function(...)
           local offers=initial(...)
           offers[1].amount=2
           return offers
          end
          S=trade_session(2,{coop=true})
          LOCAL=1
          env.AddTradeToShipQueue(make_id('9001'),env.ConvertStringTo64Bit('500'),1,false)
          LOCAL=0
          local wire=S.section()
          local x=pushed[1][2]
          local item=string.format('58%02x',#x/2)..x
          local first='012f0002'..item..item
          wire.apply(50,{first,''})
          DUE={[50]='1:88:'..x..';1:88:'..x,[51]='2:88:'..x,[55]='1:88:'..x}
          S.apply(50)
          -- The native ring accepts an identical retransmission without a second due event.
          -- The source tracker must not reuse its old send tick for the fresh click at 52.
          wire.apply(50,{first,''})
          wire.apply(51,{'','01300001'..item})
          S.apply(51)
          wire.apply(55,{'01340001'..item,''})
          S.apply(55)
        ''')
        self.assertEqual(values(g.results), ['50:1', '50:1', '51:0', '55:1'])
        self.assertEqual(len(values(g.stock_calls)), 3)
        self.assertEqual(len(set(values(g.stock_calls))), 1)
        self.assertEqual(len(values(g.NOTES)), 1)

    def test_removing_an_offer_protects_both_calls_against_a_stale_slider(self):
        # Two stock menu callbacks. The stale slider would restore BOTH the limit and the offer.
        # Verify the same decision at the wrap of the wire clock and on the eighth pilot's client.
        for delay in (0, 1, 29):
            for own in (1, 2, 8):
                with self.subTest(delay=delay, own=own):
                    lua, g = client(coop=True)
                    lua.execute(f'own={own};late={delay}')
                    lua.execute('''
                      SLOT_SHIPS['500']=8
                      S=trade_session(own,{coop=true})
                      local wire=S.section()
                      local t=65536
                      local function edit(op,station,ware,arg)
                       return op..gate.ui_replay_ref(station)..string.format('%02x',#ware)..
                        X4LAN_UI_REPLAY_CORE.bin2hex(ware)..arg
                      end
                      local function submit(slot,source,now,events)
                       local payload=string.format('01%02x%02x%02x',source%256,math.floor(source/256)%256,#events)
                       for _,h in ipairs(events) do
                        payload=payload..string.format('59%02x',#h/2)..h
                        DUE[now]=(DUE[now] or '')..slot..':89:'..h..';'
                       end
                       local slots={'','','','','','','',''}
                       slots[slot]=payload
                       wire.apply(now,slots)
                      end
                      local remove={edit('05','300','ore',''),edit('01','300','ore','00')}
                      local slider={edit('03','300','ore','50000000'),edit('01','300','ore','01')}
                      DUE={}
                      submit(1,t-3,t,remove)
                      if late>0 then S.apply(t) end
                      submit(2,t-1,t+late,slider)
                      submit(8,t-1,t+late,{edit('04','300','ore','11000000'),edit('02','300','ore','01'),
                        edit('03','400','ore','33000000'),edit('03','300','ice','22000000')})
                      S.apply(t+late)
                      -- An identical slider click made after the removal is a fresh edit.
                      submit(2,t+late+1,t+late+4,slider)
                      S.apply(t+late+4)
                    ''')
                    self.assertEqual([x[-1] for x in values(g.results)], list('1100111111'))
                    self.assertEqual([x[:4] for x in values(g.runs)],
                                     ['1:05', '1:01', '8:04', '8:02', '8:03', '8:03', '2:03', '2:01'])
                    refusals = [s.split('what=')[1] for s in values(g.logs) if 'op=89 result=refused' in s]
                    self.assertEqual(refusals, ['SetContainerBuyLimitOverride setting_changed',
                                                'SetContainerWareIsBuyable setting_changed'])
                    self.assertEqual(len(values(g.NOTES)), int(own == 2))
                    self.assertEqual([s.split('|')[0] for s in values(g.SAID)], ['trade_refused'] if own == 2 else [])

    def test_only_successful_coop_edits_reserve_the_offer(self):
        for coop, failed in ((True, True), (False, False), (True, False)):
            with self.subTest(coop=coop, failed=failed):
                lua, g = client(coop=True)
                lua.execute(f'own=2;coop={str(coop).lower()};failed={str(failed).lower()}')
                lua.execute('''
                  S=trade_session(own,{coop=coop})
                  local run=gate.ui_trade_run
                  gate.ui_trade_run=function(slot,h)
                   if failed and slot==1 then return 0,'gone' end
                   return run(slot,h)
                  end
                  local ref=gate.ui_replay_ref('300')..'036f7265'
                  DUE={[50]='1:89:04'..ref..'01000000;2:89:06'..ref..';2:89:02'..ref..'00'}
                  S.apply(50)
                ''')
                self.assertEqual([x[:4] for x in values(g.runs)], ([] if failed else ['1:04']) +
                                 (['2:06', '2:02'] if failed or not coop else []))
                self.assertEqual(len(values(g.NOTES)), int(coop and not failed))

    def test_company_cannot_overbook_the_same_station_offer(self):
        # A buys 180 of 181. B's competing 180 cannot silently become 1. An explicit 1 is valid.
        # Two ships also race to meet the last 66 of demand. An unrelated trade is unaffected.
        for delayed in (False, True):
            for own in (1, 2):
                with self.subTest(delayed=delayed, own=own):
                    lua, g = client(coop=True)
                    lua.execute(f"own={own};delayed={str(delayed).lower()}")
                    lua.execute('''
                      local initial=env.GetTradeList
                      local amounts={181,66}
                      env.GetTradeList=function(...)
                        local rows=initial(...)
                        for k,row in ipairs(rows) do row.amount=amounts[k] end
                        return rows
                      end
                      S=trade_session(own,{coop=true})
                      LOCAL=1
                      local a,b=env.ConvertStringTo64Bit('500'),env.ConvertStringTo64Bit('400')
                      env.AddTradeToShipQueue(make_id('9001'),a,180,false)
                      env.AddTradeToShipQueue(make_id('9001'),b,180,false)
                      env.AddTradeToShipQueue(make_id('9002'),a,66,false)
                      env.AddTradeToShipQueue(make_id('9002'),b,66,false)
                      env.AddTradeToShipQueue(make_id('9001'),b,1,false)
                      LOCAL=0
                      local wire=S.section()
                      local function section(t,h) return string.format('01%02x000158%02x',t,#h/2)..h end
                      local function pair(t,first,second)
                       local x,y=pushed[first][2],pushed[second][2]
                       wire.apply(t,{section(t-3,x),not delayed and section(t-3,y) or ''})
                       DUE={[t]='1:88:'..x..(delayed and '' or ';2:88:'..y)}
                       S.apply(t)
                       if delayed then
                        wire.apply(t+1,{'',section(t-2,y)})
                        DUE[t+1]='2:88:'..y;S.apply(t+1)
                       end
                      end
                      pair(50,1,2)
                      pair(56,3,4)
                      amounts[1]=1
                      DUE[80]='2:88:'..pushed[5][2];S.apply(80)
                    ''')
                    calls = values(g.stock_calls)
                    self.assertEqual(len(calls), 3, calls)
                    self.assertIn(';id:500;180;', calls[0])
                    self.assertIn(';id:500;66;', calls[1])
                    self.assertIn(';id:400;1;', calls[2])
                    self.assertEqual(len(values(g.NOTES)), 2 if own == 2 else 0)

    def test_conflicting_price_edits_preserve_the_first_then_accept_a_fresh_change(self):
        # A solar plant, two open menus. A separate side, ware or storage limit must remain editable.
        for delayed in (False, True):
            for own in (1, 2):
                with self.subTest(delayed=delayed, own=own):
                    lua, g = client(coop=True)
                    lua.execute(f"own={own};delayed={str(delayed).lower()}")
                    lua.execute('''
                      S=X4LAN_UI_REPLAY_CORE.session({gate=gate,C=C,env=env,log=log,mask=1024,coop=true,
                        own_slot=own,slots=2,slot_ships=function() return SLOT_SHIPS end,
                        notify=function(text) NOTES[#NOTES+1]=text end})
                      LOCAL=1
                      local st=env.ConvertStringTo64Bit('300')
                      env.SetContainerWarePriceOverride(st,'energycells',false,14)
                      env.SetContainerWarePriceOverride(st,'energycells',false,19)
                      env.SetContainerWarePriceOverride(st,'energycells',true,13)
                      env.SetContainerWarePriceOverride(st,'ore',false,45)
                      env.SetContainerStockLimitOverride(st,'energycells',5000)
                      env.ClearContainerWarePriceOverride(st,'energycells',false)
                      LOCAL=0
                      local wire=S.section()
                      local function section(t,h) return string.format('01%02x000158%02x',t,#h/2)..h end
                      local a,b=pushed[1][2],pushed[2][2]
                      wire.apply(50,{section(47,a),not delayed and section(47,b) or ''})
                      DUE={[50]='1:88:'..a..(delayed and '' or ';2:88:'..b)}
                      S.apply(50)
                      if delayed then
                       wire.apply(51,{'',section(48,b)})
                       DUE[51]='2:88:'..b;S.apply(51)
                      end
                      DUE[52]='2:88:'..pushed[3][2]..';2:88:'..pushed[4][2]..';2:88:'..pushed[5][2]
                      S.apply(52)
                      wire.apply(56,{'',section(53,pushed[6][2])})
                      DUE[56]='2:88:'..pushed[6][2];S.apply(56)
                    ''')
                    calls = values(g.stock_calls)
                    self.assertEqual(len(calls), 5, calls)
                    self.assertIn(';false;14)', calls[0])
                    self.assertTrue(calls[-1].startswith('ClearContainerWarePriceOverride'))
                    self.assertEqual(len(values(g.NOTES)), int(own == 2))
                    self.assertEqual(sum('setting_changed' in line for line in values(g.logs)), 1)

    def capture_and_apply(self, code, slot=2, coop=False, at_apply=''):
        """Client `slot` captures; both clients apply the event at tick 50: their stock calls and results."""
        lua, g = client(coop)
        pushed = captured(lua, g, slot, code)
        out = []
        for _ in (1, 2):
            other, h = client(coop)
            other.execute(f'S=trade_session({3-slot});{at_apply}')
            due = ';'.join(f'{slot}:{p[1]}:{p[2]}' for p in pushed)
            other.execute(f"DUE={{[50]='{due}'}};S.apply(50)")
            out.append((values(h.stock_calls), values(h.results), [line for line in values(h.logs) if 'UI_REPLAY_APPLIED' in line], h))
        self.assertEqual(out[0][:3], out[1][:3])
        return out[0]

    def test_factions_slot_2_trades_with_its_own_faction_paying(self):
        calls, results, logs, h = self.capture_and_apply(
            "env.AddTradeToShipQueue(make_id('9001'),env.ConvertStringTo64Bit('200'),10,true);"
            "env.SignalObject(C.GetPlayerID(),'docked_player_trade_added',make_id('200'))")
        self.assertEqual(calls, ['AddTradeToShipQueue(id:9001;id:200;10;true)@x4lan_player2', 'SignalObject(id:4242;docked_player_trade_added;id:200)@player'])
        self.assertEqual(results, ['50:1', '50:1'])
        self.assertIn('what=AddTradeToShipQueue scope', logs[0])
        self.assertEqual(values(h.scopes), [2])

    def test_coop_slot_2_pays_from_the_shared_wallet(self):
        calls, results, logs, h = self.capture_and_apply(
            "env.TransferPlayerMoneyTo(1000,env.ConvertStringTo64Bit('300'))", coop=True)
        self.assertEqual(calls, ['TransferPlayerMoneyTo(1000;id:300)@player'])
        self.assertEqual(values(h.scopes), [])
        self.assertIn('what=TransferPlayerMoneyTo ', logs[0] + ' ')

    def test_transfers_require_the_full_balance_at_apply(self):
        # Map withdrawals are negative deposits. The construction menu can use the inverse function.
        lua, g = client(True)
        calls = [('TransferPlayerMoneyTo', -300), ('TransferMoneyToPlayer', 300),
                 ('TransferPlayerMoneyTo', 300), ('TransferMoneyToPlayer', -300)]
        pushed = captured(lua, g, 2, ';'.join(
            f"env.{name}({amount},env.ConvertStringTo64Bit('300'))" for name, amount in calls))
        self.assertEqual(len(pushed), 4)
        due = ';'.join(f'2:{p[1]}:{p[2]}' for p in pushed)
        for slot, coop in ((1, 'true'), (2, 'true'), (1, 'nil'), (2, 'nil')):   # one company for all, and own companies
            other, h = client(True)
            other.execute("""
                local read=env.GetComponentData
                env.GetComponentData=function(id,key)
                 if key=='money' and DEC(id)=='300' then return BALANCE end
                 return read(id,key)
                end
            """)
            other.execute(f"S=trade_session({slot},{{coop={coop}}});DUE={{[50]='{due}',[60]='{due}'}}")
            other.execute("BALANCE=100;MONEY[2]=29999;S.apply(50)")
            self.assertEqual(values(h.stock_calls), [])
            self.assertEqual(len(values(h.NOTES)), 1 if slot == 2 else 0)
            self.assertEqual(sum('insufficient_funds source=station' in x for x in values(h.logs)), 2)
            self.assertEqual(sum('insufficient_funds source=company' in x for x in values(h.logs)), 2)
            other.execute("BALANCE=300;MONEY[2]=30000;S.apply(60)")
            self.assertEqual(values(h.stock_calls), [f'{name}({amount};id:300)@player' for name, amount in calls])

    def test_apart_a_transfer_hangs_on_the_click_alone(self):
        """Dynamic Sector Loading, the players far from each other: the PCs may hold unlike sums for some steps. X4's own call
        runs on both then, as before the check; together, the one that sees too little refuses."""
        lua, g = client(True)
        pushed = captured(lua, g, 2, "env.TransferMoneyToPlayer(300,env.ConvertStringTo64Bit('300'))")
        due = ';'.join(f'2:{p[1]}:{p[2]}' for p in pushed)
        for apart, ran in (('true', [1, 1]), ('nil', [1, 0])):
            seen = []
            for balance in (300, 100):
                other, h = client(True)
                other.execute("local read=env.GetComponentData;env.GetComponentData=function(id,key) "
                              f"if key=='money' and DEC(id)=='300' then return {balance} end return read(id,key) end")
                other.execute(f"S=trade_session(1,{{coop=true,apart={apart}}});DUE={{[50]='{due}'}};S.apply(50)")
                seen.append(len(values(h.stock_calls)))
            self.assertEqual(seen, ran)

    def test_a_refused_money_transfer_is_said_on_the_own_players_screen(self):
        """A second player transferring funds to a station may be refused. A station account call of the
        own player that is refused, at the click (not sent) or at the apply (skipped on every client), shows its info line on
        that player's client only; a transfer that runs shows nothing. Slots 2, 3 and 8, coop and factions."""
        deposit = "env.SetMaxBudget(env.ConvertStringTo64Bit('300'),1500);env.SetMinBudget(env.ConvertStringTo64Bit('300'),1000);" \
                  "env.TransferPlayerMoneyTo(1000,env.ConvertStringTo64Bit('300'))"
        for coop in (True, False):
            for k in (2, 3, 8):
                with self.subTest(coop=coop, slot=k):
                    lua, g = client(coop)
                    lua.execute(f"SLOT_SHIPS={{['100']=1,['200']={k}}}")
                    pushed = captured(lua, g, k, deposit)
                    self.assertEqual(len(pushed), 3)
                    due = ';'.join(f'{k}:{p[1]}:{p[2]}' for p in pushed)
                    # it runs: the stock calls, no line
                    lua.execute(f"DUE={{[50]='{due}'}};S.apply(50)")
                    self.assertEqual(values(g.stock_calls)[-1].split('@')[0], 'TransferPlayerMoneyTo(1000;id:300)')
                    self.assertEqual(values(g.NOTES), [])
                    # the slot has no ship at the apply: skipped everywhere, one line on its own client (throttled)
                    lua.execute(f"SLOT_SHIPS={{['100']=1}};DUE={{[150]='{due}'}};S.apply(150)")
                    notes = values(g.NOTES)
                    self.assertEqual(len(notes), 1)
                    self.assertIn('no ship', notes[0])
                    self.assertEqual({s.split('|')[0] for s in values(g.SAID)}, {'trade_refused'})
                    # another client applies the same skip silently
                    other, h = client(coop)
                    other.execute(f"SLOT_SHIPS={{['100']=1}};S=trade_session(1);DUE={{[150]='{due}'}};S.apply(150)")
                    self.assertEqual((values(h.NOTES), values(h.SAID)), ([], []))
                    # refused at the click (the native queue said no): its line at once
                    lua.execute(f"S=trade_session({k});PUSH_RESULT=0;S.tick=400;LOCAL=1;{deposit};LOCAL=0;PUSH_RESULT=nil")
                    notes = values(g.NOTES)
                    self.assertEqual(len(notes), 2)
                    self.assertIn('could not be sent (native)', notes[1])

    def test_the_money_lines(self):
        lua, g = client()
        say = lua.eval('X4LAN_UI_TRADE.money_refusal')
        self.assertIn('no ship', say('TransferPlayerMoneyTo no_ship'))
        self.assertIn('no ship', say('SetMinBudget no_faction'))
        self.assertIn("not your faction's", say('TransferMoneyToPlayer not_owner'))
        self.assertIn('gone', say('TransferPlayerMoneyTo gone'))
        self.assertIn('(offer)', say('offer'))
        self.assertEqual(sorted(lua.eval('X4LAN_UI_TRADE.MONEY').keys()), ['SetMaxBudget', 'SetMinBudget', 'TransferMoneyToPlayer', 'TransferPlayerMoneyTo'])

    def test_slot_1_is_the_player_faction_in_both_modes(self):
        for coop in (False, True):
            calls, results, _, h = self.capture_and_apply("env.SetMinBudget(env.ConvertStringTo64Bit('400'),1000)", slot=1, coop=coop)
            self.assertEqual(calls, ['SetMinBudget(id:400;1000)@player'])
            self.assertEqual(values(h.scopes), [])

    def test_an_offer_that_changed_is_refused_on_every_client(self):
        calls, results, logs, _ = self.capture_and_apply(
            "env.AddTradeToShipQueue(make_id('9001'),env.ConvertStringTo64Bit('200'),10,true)",
            at_apply="OFFERS['300'][3]={id='9003',ware='energycells',isselloffer=true}")
        self.assertEqual(calls, [])
        self.assertEqual(results, ['50:0'])
        self.assertIn('AddTradeToShipQueue offer_changed was=1 now=2 kind=sell mission=0 list=station of=3', logs[0])
        # The second of two matching offers resolves to the second again.
        lua, g = client()
        lua.execute("OFFERS['300'][3]={id='9003',ware='energycells',isselloffer=true}")
        pushed = captured(lua, g, 2, "env.AddTradeToShipQueue(make_id('9003'),env.ConvertStringTo64Bit('200'),5,true)")
        lua.execute(f"S2=trade_session(1);stock_calls={{}};DUE={{[51]='2:{pushed[0][1]}:{pushed[0][2]}'}};S2.apply(51)")
        self.assertEqual(values(g.stock_calls), ['AddTradeToShipQueue(id:9003;id:200;5;true)@x4lan_player2'])

    def test_offer_ref_and_resolve_offer_pass_onlyknown_false(self):
        # Split Companies (v0.29.0.1): when a station is outside Slot 1's radar coverage,
        # GetTradeList(station) (onlyknown=true default) returns {}. Both T.offer_ref and T.resolve_offer
        # must pass GetTradeList(station, nil, false) so canonical replay resolves identically on every client.
        lua, g = client()
        lua.execute("OWNERS['500']='x4lan_player2';HIDE_WHEN_ONLYKNOWN=true")
        pushed = captured(lua, g, 2, "env.AddTradeToShipQueue(make_id('9001'),env.ConvertStringTo64Bit('500'),10,false)")
        self.assertEqual(len(pushed), 1)
        capture_calls = values(g.TRADE_LIST_CALLS)
        self.assertEqual(len(capture_calls), 1)
        self.assertEqual((capture_calls[0].station, capture_calls[0].ware, capture_calls[0].onlyknown, capture_calls[0].n),
                         ('300', None, False, 3))

        # Apply on Slot 1 (where onlyknown=true would return {}): resolves and applies identically without offer_changed.
        other, h = client()
        other.execute("OWNERS['500']='x4lan_player2';HIDE_WHEN_ONLYKNOWN=true;S=trade_session(1)")
        due = f"2:{pushed[0][1]}:{pushed[0][2]}"
        other.execute(f"DUE={{[50]='{due}'}};S.apply(50)")
        self.assertEqual(values(h.stock_calls), ['AddTradeToShipQueue(id:9001;id:500;10;false)@x4lan_player2'])
        self.assertEqual(values(h.results), ['50:1'])
        apply_calls = values(h.TRADE_LIST_CALLS)
        self.assertEqual(len(apply_calls), 2)      # once as every PC's own view, once inside the company's (what own_offers counts)
        for call in apply_calls:
            self.assertEqual((call.station, call.ware, call.onlyknown, call.n), ('300', None, False, 3))

    def test_the_authority_rule(self):
        cases = (
            # another slot's ship, both modes
            ("env.TransferPlayerMoneyTo(10,env.ConvertStringTo64Bit('100'))", False, 'slot_ship'),
            ("env.TransferPlayerMoneyTo(10,env.ConvertStringTo64Bit('100'))", True, 'slot_ship'),
            # factions: the player's station is not slot 2's; coop: it is everyone's
            ("env.SetMinBudget(env.ConvertStringTo64Bit('400'),5)", False, 'not_owner'),
            ("env.SetMinBudget(env.ConvertStringTo64Bit('400'),5)", True, None),
            # the own ship takes no trade order, only the trade computer (immediate)
            ("env.AddTradeToShipQueue(make_id('9001'),env.ConvertStringTo64Bit('200'),10,false)", False, 'slot_ship'),
            # a player ship that is no slot ship: coop only
            ("env.AddTradeToShipQueue(make_id('9002'),env.ConvertStringTo64Bit('500'),3,false)", True, None),
            ("env.AddTradeToShipQueue(make_id('9002'),env.ConvertStringTo64Bit('500'),3,false)", False, 'not_owner'),
        )
        for code, coop, why in cases:
            with self.subTest(code=code, coop=coop):
                calls, results, logs, _ = self.capture_and_apply(code, coop=coop)
                if why:
                    self.assertEqual(calls, [])
                    self.assertEqual(results, ['50:0'])
                    self.assertIn(why, logs[0])
                else:
                    self.assertEqual(len(calls), 1)
                    self.assertEqual(results, ['50:1'])

    def test_the_own_ship_takes_a_trade_order_while_its_player_holds_no_post_on_it(self):
        # The owner's 0.27.2 game (19 Dec): player 2 on foot gave its own ship (its pilot ship, kept while it walks) a
        # trade order on the map; every client skipped it 'slot_ship'. The gate's post rule (uirep_slot_ship_for) decides
        # now, as for the orders family: no post held -> the order runs in the slot's scope; a post held -> refused;
        # another slot's ship -> refused. Both modes, every client alike.
        order = "env.AddTradeToShipQueue(make_id('9001'),env.ConvertStringTo64Bit('200'),10,false)"
        rule = "gate.ui_replay_ship_refused=function(id,slot) refused_asked=(refused_asked or 0)+1;return (HELD or {})[id] or 0 end;"
        for coop in (False, True):
            for held, why in ((None, None), ("HELD={['200']=1};", 'slot_ship')):
                with self.subTest(coop=coop, held=bool(held)):
                    calls, results, logs, h = self.capture_and_apply(order, coop=coop, at_apply=rule + (held or ''))
                    if why:
                        self.assertEqual((calls, results), ([], ['50:0']))
                        self.assertIn(why, logs[0])
                    else:
                        self.assertEqual(calls, ['AddTradeToShipQueue(id:9001;id:200;10;false)@' + ('player' if coop else 'x4lan_player2')])
                        self.assertEqual(results, ['50:1'])
                    self.assertGreaterEqual(h.refused_asked or 0, 1)
            with self.subTest(coop=coop, other_slot=True):
                calls, results, logs, _ = self.capture_and_apply(
                    "env.AddTradeToShipQueue(make_id('9001'),env.ConvertStringTo64Bit('100'),10,false)", coop=coop, at_apply=rule)
                self.assertEqual((calls, results), ([], ['50:0']))
                self.assertIn('slot_ship', logs[0])

    def test_factions_players_2_to_8_order_their_own_fleet_ships_and_never_player_1s(self):
        # Run ftr2 (10 Dec): player 2's fleet freighter was `player`'s (the fleet fixture's hand-over), slot 1's company in
        # factions mode: refused not_owner on both clients, rightly. Slot k's own company's freighter (x4lan_player<k>)
        # takes the order on every client, in slot k's faction scope, for slot 2, 3 and 8 alike.
        code = "env.AddTradeToShipQueue(make_id('9002'),env.ConvertStringTo64Bit('500'),3,false)"
        for k in (2, 3, 8):
            for fleet, why in (('x4lan_player%d' % k, None), ('player', 'not_owner')):
                with self.subTest(slot=k, fleet=fleet):
                    world = (f"SLOT_SHIPS={{['100']=1,['200']={k}}};OWNERS['200']='x4lan_player{k}';OWNERS['300']='x4lan_player{k}';"
                             f"OWNERS['500']='{fleet}';"
                             "gate.ui_trade_scope=function(slot) SCOPE='x4lan_player'..slot;scopes[#scopes+1]=slot;return 1 end")
                    lua, g = client()
                    lua.execute(world)
                    pushed = captured(lua, g, k, code)
                    self.assertEqual(len(pushed), 1)
                    out = []
                    for here in (1, k):                      # player 1's client and player k's own
                        other, h = client()
                        other.execute(world)
                        other.execute(f"S=trade_session({here});DUE={{[50]='{k}:{pushed[0][1]}:{pushed[0][2]}'}};S.apply(50)")
                        out.append((values(h.stock_calls), values(h.results), [x for x in values(h.logs) if 'UI_REPLAY_APPLIED' in x]))
                    self.assertEqual(out[0][:2], out[1][:2])
                    calls, results, logs = out[0]
                    if why:
                        self.assertEqual((calls, results), ([], ['50:0']))
                        self.assertIn('result=refused what=AddTradeToShipQueue ' + why, logs[0])
                    else:
                        self.assertEqual((calls, results), ([f'AddTradeToShipQueue(id:9002;id:500;3;false)@x4lan_player{k}'], ['50:1']))

    def test_an_offer_reserved_for_a_players_own_company_is_found_at_the_apply(self):
        # 0.29.6.2, a company each: X4's list of a station leaves out what is reserved for another faction than the player's.
        # A mission's buy offer for player 2's company was there at the click (their own view) and gone at the apply, which
        # asked as player 1's company: offer_changed on every client, for every player with a company of their own.
        code = "SCOPE='x4lan_player%d';env.AddTradeToShipQueue(make_id('9005'),env.ConvertStringTo64Bit('500'),3,false);SCOPE='player'"
        for k in (2, 3, 8):
            for after, runs in (('', True),
                                ("OFFERS['300'][3].only='player'", False),               # really another's by now
                                ("OFFERS['300'][3]=nil", False),                          # really gone
                                (f"OFFERS['300'][4]={{id='9006',ware='medicalsupplies',isbuyoffer=true,ismissionoffer=true,only='x4lan_player{k}'}}", False)):
                with self.subTest(slot=k, after=after):
                    world = (f"SLOT_SHIPS={{['100']=1,['200']={k}}};for _,o in ipairs({{'200','300','500'}}) do OWNERS[o]='x4lan_player{k}' end;"
                             "gate.ui_trade_scope=function(slot) SCOPE='x4lan_player'..slot;scopes[#scopes+1]=slot;return 1 end;"
                             f"OFFERS['300'][3]={{id='9005',ware='medicalsupplies',isbuyoffer=true,ismissionoffer=true,only='x4lan_player{k}'}};"
                             "local all=env.GetTradeList;env.GetTradeList=function(station,ship,known) local out={};"
                             "for _,td in ipairs(all(station,ship,known)) do local only;for _,o in ipairs(OFFERS['300']) do if ids[td.id]==o.id then only=o.only end end;"
                             "if not only or only==SCOPE then out[#out+1]=td end end;return out end")
                    lua, g = client()
                    lua.execute(world)
                    pushed = captured(lua, g, k, code % k)
                    self.assertEqual(len(pushed), 1)
                    out = []
                    for here in (1, k):
                        other, h = client()
                        other.execute(world)
                        other.execute(f"S=trade_session({here});{after or 'do end'};DUE={{[50]='{k}:{pushed[0][1]}:{pushed[0][2]}'}};S.apply(50)")
                        self.assertEqual(other.eval('SCOPE'), 'player')                  # the company's view is closed again, refused or not
                        out.append((values(h.stock_calls), values(h.results), [x for x in values(h.logs) if 'UI_REPLAY_APPLIED' in x][0]))
                    self.assertEqual(out[0], out[1])
                    calls, results, row = out[0]
                    if runs:
                        self.assertEqual((calls, results), ([f'AddTradeToShipQueue(id:9005;id:500;3;false)@x4lan_player{k}'], ['50:1']))
                        self.assertIn('what=AddTradeToShipQueue scope own_offer', row)
                    else:
                        self.assertEqual((calls, results), ([], ['50:0']))
                        self.assertIn('AddTradeToShipQueue offer_changed', row)

    def test_a_slot_without_a_ship_or_a_faction_runs_nothing(self):
        calls, results, logs, _ = self.capture_and_apply("env.SetMinBudget(env.ConvertStringTo64Bit('300'),5)", at_apply="SLOT_SHIPS={['100']=1}")
        self.assertEqual((calls, results), ([], ['50:0']))
        self.assertIn('no_ship', logs[0])

    def test_a_reference_gone_is_equal_everywhere_a_mismatch_stops(self):
        calls, results, _, h = self.capture_and_apply("env.SetMinBudget(env.ConvertStringTo64Bit('300'),5)", at_apply="KNOWN['300']=nil")
        self.assertEqual((calls, results), ([], ['50:0']))
        self.assertIsNone(h.FAILED)
        calls, results, _, h = self.capture_and_apply("env.SetMinBudget(env.ConvertStringTo64Bit('300'),5)", at_apply="KNOWN['300']='deadbeef'")
        self.assertEqual(h.FAILED, 'ui_ref_mismatch')

    def test_a_scope_that_did_not_close_as_it_opened_is_reported(self):
        calls, results, logs, h = self.capture_and_apply("env.SetMinBudget(env.ConvertStringTo64Bit('300'),5)", at_apply='SCOPE_END=0')
        self.assertEqual(results, ['50:0'])
        self.assertIn('what=scope', logs[0])

    def test_the_ffi_events_run_natively_after_the_same_check(self):
        lua, g = client()
        lua.execute('S=trade_session(1)')
        ref300 = '%016x' % 300 + '55667788'
        ref400 = '%016x' % 400 + '99887766'
        lua.execute(f"DUE={{[50]='2:89:00{ref300}0700000003627579;2:89:00{ref400}00'}};S.apply(50)")
        self.assertEqual(values(g.runs), ['2:00' + ref300 + '0700000003627579'])
        self.assertEqual(values(g.results), ['50:1', '50:0'])
        logs = [line for line in values(g.logs) if 'UI_REPLAY_APPLIED' in line]
        self.assertIn('what=SetContainerTradeRule', logs[0])
        self.assertIn('what=ffi not_owner', logs[1])

    def test_an_unknown_global_stops(self):
        lua, g = client()
        lua.execute("S=trade_session(1);DUE={[50]='2:88:0c00'};S.apply(50)")
        self.assertEqual(g.FAILED, 'ui_trade_op')


class SignalTests(unittest.TestCase):
    def test_the_docked_trade_signal_is_traded_for_every_slot_the_rest_stays_with_the_events_family(self):
        lua, g = client()
        lua.execute("S=trade_session(2,{mask=1024+256});LOCAL=1;"
                    "env.SignalObject(C.GetPlayerID(),'docked_player_trade_added',make_id('200'));env.SignalObject(make_id('100'),'accept');LOCAL=0")
        pushed = values(g.pushed)
        self.assertEqual([p[1] for p in pushed], [0x58])
        self.assertTrue(pushed[0][2].startswith('0a'))   # SignalObject, the trade family's tenth global
        self.assertTrue(any('UI_REPLAY_REFUSED what=SignalObject why=slot' in line for line in values(g.logs)))
        self.assertEqual(values(g.stock_calls), [])


class FrameTests(unittest.TestCase):
    def test_the_fund_reaches_each_slot_faction_that_is_not_the_player_once(self):
        for coop, expect in ((False, ['AddPlayerMoney(5000000)@x4lan_player2']), (True, [])):
            lua, g = client(coop)
            lua.execute('S=trade_session(1,{fund=50000,fleet_tick=10});S.frame(9);S.frame(10);S.frame(11)')
            self.assertEqual(values(g.stock_calls), expect, coop)
            rows = [line for line in values(g.logs) if 'UI_TRADE_FUND' in line]
            self.assertEqual(len(rows), 0 if coop else 1)
            if not coop:
                self.assertIn('tick=10 slot=2 faction=x4lan_player2 credits=50000 scope=1', rows[0])

    def test_the_receipt_and_the_money_rows(self):
        lua, g = client()
        lua.execute("S=trade_session(1);r1=S.frame(119);r2=S.frame(120);MONEY[2]=1000;LOOP['200']=true;r3=S.frame(121)")
        self.assertEqual(g.r1, 'PUIREP_1:x|UITRADE_1:500000,1234500;0;0')
        self.assertEqual(g.r1, g.r2)
        self.assertEqual(g.r3, 'PUIREP_1:x|UITRADE_1:500000,1000;0;1')
        rows = [line for line in values(g.logs) if 'UI_TRADE_MONEY' in line]
        self.assertEqual(rows, ['UI_TRADE_MONEY tick=119 UITRADE_1:500000,1234500;0;0', 'UI_TRADE_MONEY tick=121 UITRADE_1:500000,1000;0;1'])
        self.assertTrue(any(line.startswith('UI_TRADE_STATUS tick=120 ui_trade=live lua=0/0/0/0') for line in values(g.logs)))

    def test_the_trade_view_of_factions_mode(self):
        lua, g = client()
        lua.execute('''S=trade_session(2)
          out=env.GetPlayerMoney();LOCAL=1;mine=env.GetPlayerMoney();list=env.GetTradeShipList();LOCAL=0''')
        self.assertEqual(g.out, 777)                    # outside this client's UI: the stock answer
        self.assertEqual(g.mine, 12345)                 # client 2's UI: x4lan_player2's account, in credits
        self.assertEqual([lua.eval('DEC(list[%d].shipid)' % i) for i in (1, 2)], ['500', '200'])
        self.assertTrue(any('UI_TRADE_VIEW slot=2 faction=x4lan_player2' in line for line in values(g.logs)))
        for slot, coop in ((1, False), (2, True)):
            lua, g = client(coop)
            lua.execute(f'S=trade_session({slot});LOCAL=1;mine=env.GetPlayerMoney();n=#env.GetTradeShipList();LOCAL=0')
            self.assertEqual((g.mine, g.n), (777, 1), (slot, coop))

    def test_fpres_open_trade_view_never_poisons_slot_company_after_ship_sale(self):
        """Local trade view calls while fpres_open==1 must never poison slot_company[2] to 'player',
        so selling slot 2's active ship still keeps canonical authority 'x4lan_player2' identically on slots 1 and 2."""
        c1, g1 = client()
        c2, g2 = client()
        for slot, lua in ((1, c1), (2, c2)):
            lua.execute(f'''
              FPRES=0
              gate.faction_present_open=function() return FPRES end
              S=trade_session({slot})
              S.frame(10)
            ''')
        # On Slot 2, local UI reads during an open faction-present view see slot 2's ship swapped to 'player'.
        c2.execute('''
          LOCAL=1;FPRES=1;OWNERS['200']='player'
          money_during_fpres=env.GetPlayerMoney()
          ships_during_fpres=#env.GetTradeShipList()
          LOCAL=0;FPRES=0;OWNERS['200']='x4lan_player2'
        ''')
        self.assertEqual(g2.money_during_fpres, 777)
        self.assertEqual(g2.ships_during_fpres, 1)
        # Capture Slot 2's SetVirtualCargoMode on its station '300' (x4lan_player2).
        c2.execute("LOCAL=1;env.SetVirtualCargoMode(make_id('300'),true,-1);LOCAL=0")
        pushed = values(g2.pushed)
        self.assertEqual(len(pushed), 1)
        due = f"2:{pushed[0][1]}:{pushed[0][2]}"
        # Slot 2 sells its active ship '200' to an NPC wharf ('terran') on both clients, then both apply the due event.
        for slot, lua, g in ((1, c1, g1), (2, c2, g2)):
            lua.execute(f"OWNERS['200']='terran';DUE={{[20]='{due}'}};S.apply(20)")
            self.assertEqual(values(g.results), ['20:1'], f'slot {slot} refused: {values(g.logs)}')
            self.assertFalse(any('not_owner' in line for line in values(g.logs)), values(g.logs))
            self.assertTrue(any(call.startswith('SetVirtualCargoMode(id:300;true;-1)@') for call in values(g.stock_calls)),
                            values(g.stock_calls))

    def sale_and_trade(self, clients):
        """Player 2's ship goes to the yard, then player 2's trade event for its own station runs on every client: the results."""
        for lua, _ in clients:
            lua.execute("OWNERS['200']='terran'")
        lua, g = clients[1]   # player 2's PC
        lua.execute("LOCAL=1;env.SetVirtualCargoMode(make_id('300'),true,-1);LOCAL=0")
        pushed = values(g.pushed)
        for lua, _ in clients:
            lua.execute(f"DUE={{[20]='2:{pushed[-1][1]}:{pushed[-1][2]}'}};S.frame(20)")
        return [values(g.results) for _, g in clients]

    def test_the_company_kept_is_the_one_of_the_last_step(self):
        """The slot's ship had another company's owner once (another player's ship): every PC keeps the last one, a PC that
        came later too (24 Dec: the first one stayed kept until the slot's next trade)."""
        clients = [client(), client(), client()]
        for slot, (lua, _) in enumerate(clients[:2], 1):
            lua.execute(f"OWNERS['200']='player';S=trade_session({slot});S.frame(10);OWNERS['200']='x4lan_player2';S.frame(11)")
        clients[2][0].execute('S=trade_session(1);S.frame(12)')
        self.assertEqual(self.sale_and_trade(clients), [['20:1']] * 3)

    def test_a_joiner_after_the_sale_has_the_company_the_others_kept(self):
        """Player 2 sold their ship, then a third PC joins: the join package brings the kept company, for the Lua families and
        the native one, so player 2's trade runs on every PC (24 Dec: the joiner refused it, a desync)."""
        clients = [client(), client(), client()]
        for slot, (lua, _) in enumerate(clients[:2], 1):
            lua.execute(f"S=trade_session({slot});S.frame(10);OWNERS['200']='terran';S.frame(11);TEXT=S.companies.state()")
        texts = [g.TEXT for _, g in clients[:2]]
        self.assertEqual(texts, ['v1|1:player,2:x4lan_player2'] * 2)
        joiner, g = clients[2]
        joiner.execute(f"""OWNERS['200']='terran';natives={{}}
          gate.ui_trade_company=function(slot,id) natives[#natives+1]=slot..':'..id return 1 end
          S=trade_session(1);S.companies.restore('{texts[0]}');S.frame(12)""")
        self.assertEqual(values(g.natives), ['1:player', '2:x4lan_player2'])
        self.assertEqual(self.sale_and_trade(clients), [['20:1']] * 3)
        self.assertEqual(joiner.eval('S.companies.state()'), texts[0])   # and it can be the next joiner's source

    PLAN = """natives={};gate.ui_trade_company=function(slot,id) natives[#natives+1]=slot..':'..id return 1 end
      OF=X4LAN_UI_REPLAY_CORE.company_of({mode='factions',slots={{faction='player'},{faction='x4lan_player2'}}})"""

    def test_a_ship_given_away_does_not_change_the_givers_company(self):
        """25 Dec: player 2 gives player 1 the ship they flew last: by its owner player 2 had player 1's company from then on
        (its windows, its money). The company is settled once the ship was the plan's; a joiner's slot too."""
        clients = [client(), client(), client()]
        for slot, (lua, g) in enumerate(clients[:2], 1):
            lua.execute(self.PLAN)
            # before the companies are set up every ship is X4's player's: nothing settled for slot 2 yet
            lua.execute(f"OWNERS['200']='player';S=trade_session({slot},{{company_of=OF,slots=2}});S.frame(10);EARLY=S.companies.state()")
            lua.execute("OWNERS['200']='x4lan_player2';S.frame(11);OWNERS['200']='player';S.frame(12);TEXT=S.companies.state()")
            self.assertEqual((g.EARLY, g.TEXT), ('v1|1:player,2:player', 'v1|1:player,2:x4lan_player2'))
            self.assertEqual(sorted(values(g.natives)), ['1:', '1:player', '2:', '2:x4lan_player2'])   # forgotten, then settled once
            self.assertEqual(lua.eval('S.companies.slot_faction(2)'), 'x4lan_player2')
        joiner, g = clients[2]
        joiner.execute(self.PLAN)
        joiner.execute(f"OWNERS['200']='player';S=trade_session(1,{{company_of=OF,slots=2}});S.companies.restore('{clients[0][1].TEXT}');S.frame(12)")
        self.assertEqual(joiner.eval('S.companies.slot_faction(2)'), 'x4lan_player2')
        self.assertIn('2:x4lan_player2', values(g.natives))
        # player 2's own windows call their company 'player' and player 1's by their ID
        clients[1][0].execute('gate.faction_present_open=function() return 1 end')
        self.assertEqual([clients[1][0].eval(f'S.companies.slot_faction({k})') for k in (1, 2)], ['x4lan_player2', 'player'])

    def test_player1_without_a_ship_has_its_company(self):
        lua, g = client()
        lua.execute(self.PLAN + ";SLOT_SHIPS={};S=trade_session(1,{company_of=OF,slots=2});S.frame(10)")
        self.assertEqual((lua.eval('S.companies.slot_faction(1)'), lua.eval('S.companies.state()')), ('player', 'v1|1:player'))
        self.assertEqual(values(g.natives), ['1:', '2:', '1:player'])

    def test_a_company_the_gate_refuses_is_asked_for_again(self):
        """One row says it (native=0), then nothing until the gate has it; one without the question leaves it to the scripts."""
        for gate, rows, asked in (("ASKED=(ASKED or 0)+1;return ASKED>4 and 1 or 0", ['native=0', 'native=1'], 5), (None, ["native=none"], None)):
            with self.subTest(gate=gate):
                lua, g = client()
                lua.execute(self.PLAN + ";SLOT_SHIPS={}")
                lua.execute(f"gate.ui_trade_company=function(slot,id) if slot~=1 or id=='' then return 1 end {gate} end" if gate else "gate.ui_trade_company=nil")
                lua.execute("S=trade_session(1,{company_of=OF,slots=2});for t=10,19 do S.frame(t) end")
                logged = [x for x in values(g.logs) if x.startswith('SLOT_COMPANY ')]
                self.assertEqual([x.split()[-1] for x in logged], rows, logged)
                self.assertEqual(lua.eval('S.companies.settled_faction(1)'), 'player')
                self.assertEqual(g.ASKED, asked)

    def test_a_player_without_a_ship_still_trades_for_their_company(self):
        """25 Dec: who gave their only ship away (it is no ship of theirs any more) has their company and its money all the
        same. 29 Dec: in one shared company too, whoever lost their ship and walks; without a plan nothing says whose they are."""
        for plan, coop in (('OF', False), ('SHARED', True), (None, False)):
            with self.subTest(plan=plan):
                lua, _ = client(coop)
                lua.execute(self.PLAN + ';' + self.SHARED)
                lua.execute("S=trade_session(1,{%s});S.frame(10);SLOT_SHIPS={['100']=1};S.frame(11)" % (f'company_of={plan}' if plan else ''))
                why = lua.eval("S.trade.authority(2,env.ConvertStringTo64Bit('300'),'SetMinBudget',{})")
                self.assertEqual(why, None if plan else 'no_ship')
                self.assertEqual(lua.eval("S.trade.authority(2,env.ConvertStringTo64Bit('100'),'SetMinBudget',{})"), 'slot_ship')

    SHARED = "SHARED=X4LAN_UI_REPLAY_CORE.company_of({mode='coop',slots={{},{}}})"

    def test_on_foot_the_shared_company_s_station_takes_the_page_s_orders(self):
        """29 Dec, a player's log: their only ship lost, on foot, 78 orders to the company's stations refused 'no_ship'. Both
        ways the page sends them (the C call and the Lua call), with no ship from the session's first step on too, and never
        for a station that is another faction's."""
        for late in (True, False):
            with self.subTest(had_a_ship=late):
                lua, g = client(coop=True)
                lua.execute(self.PLAN + ';' + self.SHARED + ("" if late else ";SLOT_SHIPS={['100']=1}"))
                lua.execute("S=trade_session(1,{company_of=SHARED});S.frame(10);SLOT_SHIPS={['100']=1};S.frame(11)")
                self.assertEqual(lua.eval('S.companies.state()'), 'v1|1:player,2:player')
                self.assertEqual(sorted(values(g.natives)), ['1:', '1:player', '2:', '2:player'])   # the gate knows it as well
                lua.execute("gate.ui_trade_subject=function() return '300' end;OK,WHAT=S.trade.run(2,X4LAN_UI_TRADE.OP_FFI,'00',12)")
                self.assertEqual((g.OK, g.WHAT), (True, 'SetContainerTradeRule'))
                lua.execute("OWNERS['300']='argon';OK,WHAT=S.trade.run(2,X4LAN_UI_TRADE.OP_FFI,'00',13)")
                self.assertEqual((g.OK, g.WHAT), (False, 'ffi not_owner'))

    def test_an_order_nobody_carried_out_says_so_to_the_player_who_gave_it(self):
        """29 Dec: 78 skipped orders and no word. One chat line's text for this client's own player; for another's nothing."""
        for own, said in ((2, ["trade_refused|Your order was not carried out: you have no ship right now."]), (1, [])):
            with self.subTest(own=own):
                lua, g = client()
                lua.execute(f"S=trade_session({own});SLOT_SHIPS={{['100']=1}};gate.ui_trade_subject=function() return '300' end;DUE={{[50]='2:89:00'}};S.apply(50)")
                self.assertIn('slot=2 op=89 result=refused what=ffi no_ship', values(g.logs)[-1])
                self.assertEqual(values(g.SAID), said)

    def test_whose_company_a_plan_names(self):
        lua, _ = client()
        for plan in ('nil', '{mode="coop"}', '{mode="factions"}', '{slots={{faction="player"}}}'):
            self.assertIsNone(lua.eval(f'X4LAN_UI_REPLAY_CORE.company_of({plan})'))
        shared = lua.eval('X4LAN_UI_REPLAY_CORE.company_of({mode="coop",slots={{faction="player"},{}}})')
        self.assertEqual([shared(k) for k in (1, 2, 16)], ['player'] * 3)   # one shared company: everybody's

    def test_the_kept_companies_text(self):
        lua, g = client()
        lua.execute('S=trade_session(1)')
        self.assertEqual(lua.eval('S.companies.state()'), 'v1|')   # nothing kept yet
        lua.execute("S.companies.restore('v1|')")
        lua.execute("S.companies.restore('v1|3:x4lan_player3,1:player')")   # a gate without the native setter
        self.assertEqual(lua.eval('S.companies.state()'), 'v1|1:player,3:x4lan_player3')
        for bad in ('', 'v2|', 'v1|2:terran', 'v1|x4lan_player2', 'v1|2:x4lan_player2;3:player'):
            with self.assertRaises(Exception, msg=bad):
                lua.execute(f"S.companies.restore('{bad}')")


class ScriptTests(unittest.TestCase):
    def test_the_ops_call_the_stock_entries_as_the_menus_do(self):
        lua, g = client()
        lua.execute('''
          tools={gate=gate,C=C,env=env,own_slot=2,slot_id=function(s) return env.ConvertStringTo64Bit(tostring(s*100)) end,
            slot_lua=function(s) return make_id(tostring(s*100)) end,saved_id=function(s) return env.ConvertStringTo64Bit(s) end,
            saved_lua=function(s) return make_id(s) end}
          plan={{0,'trade_to_ship',1000},{1,'trade_from_ship',500},{2,'trade_to_ship',100,1},{3,'trade_loop',1},{4,'trade_loop','clear'},
                {5,'trade_buy','300','energycells',10,nil,1},{6,'trade_sell','300','ore',3,'500'},{7,'trade_price','300','ore',1,12},{8,'trade_budget','300',1000},
                {9,'trade_buy','300','silicon',1}}
          S=trade_session(2,{script=X4LAN_UI_REPLAY_CORE.script(plan,40,tools)})
          gate.ui_replay_local=function() return 1 end
          for t=40,49 do S.frame(t) end
        ''')
        self.assertEqual(values(g.stock_calls), ['SetLoop:200:true', 'RemoveLoop:200'])   # FFI: the native hook captures them
        pushed = [p[2][:2] for p in values(g.pushed)]
        self.assertEqual(pushed, ['02', '03', '02', '01', '0a', '01', '04', '09', '08'])
        rows = [line for line in values(g.logs) if 'UI_REPLAY_SCRIPT' in line]
        self.assertEqual(len(rows), 10)
        self.assertIn('op=trade_buy ok=true result=no_offer', rows[-1])
        with self.assertRaises(Exception):
            lua.execute("X4LAN_UI_TRADE.script_call({1,'trade_nope'},tools)")


# The top bar's planned trades: X4's sums (C.GetCreditsDueFromPlayerTrades / ...Builds) and a helper that, as X4's does,
# reads them at most once every 5 seconds (NOW) and shows its cached sum between the reads. The stock trade call queues
# an order that is due DUE_EACH (a sale).
DUE_WORLD = r'''
  NOW=0;DUE_TRADE=0;DUE_BUILD=0;DUE_EACH=5000;READS=0
  C.GetCreditsDueFromPlayerTrades=function() return DUE_TRADE end
  C.GetCreditsDueFromPlayerBuilds=function() return DUE_BUILD end
  env.Helper={}
  env.Helper.playerInfoConfigInfoText=function()
    local H=env.Helper
    if not H.playerInfoConfigTimer or H.playerInfoConfigTimer<NOW then
      H.playerInfoConfigTimer=NOW+5;H.rawplayermoneydue=C.GetCreditsDueFromPlayerTrades()+C.GetCreditsDueFromPlayerBuilds();READS=READS+1
    end
    return 'text'
  end
  local queue=env.AddTradeToShipQueue
  env.AddTradeToShipQueue=function(...) DUE_TRADE=DUE_TRADE+DUE_EACH;return queue(...) end
  tools={gate=gate,C=C,env=env}
  function look() return X4LAN_UI_TRADE.due_look(tools) end
'''


class DueTests(unittest.TestCase):
    """The credit display's "due from trades" (the game of 10 Dec 2026: planned trades showed late or not at all): every
    client reads X4's sum again at the next frame after any slot's trade order applied; nothing at the capture."""

    def client(self, slot, coop):
        lua, g = client(coop)
        lua.execute(DUE_WORLD)
        lua.execute(f'S=trade_session({slot});first=look()')       # a frame of the top bar: the cache is held 5 s
        self.assertEqual(g.first, 'due=zero real=0 trade=0 build=0 display=0 drawn=ok')
        return lua, g

    def test_a_trade_order_shows_on_every_client_the_first_frame_after_its_apply(self):
        for coop in (False, True):
            for slot, ship in ((1, '100'), (2, '200')):
                with self.subTest(coop=coop, slot=slot):
                    lua, g = self.client(slot, coop)
                    other, h = self.client(3 - slot, coop)
                    # the Confirm: captured, the order is not on the ship yet, and the display keeps what it showed
                    pushed = captured(lua, g, slot, f"NOW=1;env.AddTradeToShipQueue(make_id('9002'),env.ConvertStringTo64Bit('{ship}'),10,true)")
                    self.assertEqual(len(pushed), 1)
                    self.assertEqual(lua.eval('NOW'), 1)
                    self.assertEqual(lua.eval('env.Helper.playerInfoConfigTimer'), 5)
                    self.assertTrue(lua.eval('look()').startswith('due=zero real=0 '))
                    due = '%d:%d:%s' % (slot, pushed[0][1], pushed[0][2])
                    for c, d in ((lua, g), (other, h)):
                        c.execute(f"NOW=1;DUE={{[50]='{due}'}};S.apply(50);after=look()")
                        self.assertEqual(values(d.results), ['50:1'])
                        # X4's own number at the first frame after the apply, 4 seconds before its own next read
                        self.assertEqual(d.after, 'due=shown real=5000 trade=5000 build=0 display=5000 drawn=ok')
                        self.assertEqual(c.eval('READS'), 2)
                        rows = [x for x in values(d.logs) if 'UI_TRADE_DUE_REFRESH' in x]
                        self.assertEqual(rows, [f'UI_TRADE_DUE_REFRESH tick=50 slot={slot} timer=held'])

    def test_without_the_read_again_the_display_waits_for_its_5_seconds(self):
        lua, g = self.client(2, False)
        # another family's or another trade call's apply leaves the cache: the sum moved, the display did not
        pushed = captured(lua, g, 2, "env.SetMinBudget(env.ConvertStringTo64Bit('300'),1000)")
        lua.execute(f"NOW=1;DUE_TRADE=7000;DUE={{[50]='2:{pushed[0][1]}:{pushed[0][2]}'}};S.apply(50)")
        self.assertEqual(lua.eval('look()'), 'due=stale real=7000 trade=7000 build=0 display=0 drawn=ok')
        self.assertFalse(any('UI_TRADE_DUE_REFRESH' in x for x in values(g.logs)))
        lua.execute('NOW=6')
        self.assertEqual(lua.eval('look()'), 'due=shown real=7000 trade=7000 build=0 display=7000 drawn=ok')

    def test_an_order_that_did_not_apply_leaves_the_display(self):
        lua, g = self.client(2, False)
        pushed = captured(lua, g, 2, "env.AddTradeToShipQueue(make_id('9001'),env.ConvertStringTo64Bit('200'),10,true)")
        lua.execute("OFFERS['300'][3]={id='9003',ware='energycells',isselloffer=true}")   # the offer changed: skipped everywhere
        lua.execute(f"DUE={{[50]='2:{pushed[0][1]}:{pushed[0][2]}'}};S.apply(50)")
        self.assertEqual(values(g.results), ['50:0'])
        self.assertEqual(lua.eval('env.Helper.playerInfoConfigTimer'), 5)
        self.assertFalse(any('UI_TRADE_DUE_REFRESH' in x for x in values(g.logs)))

    def test_a_cache_not_held_is_read_anyway_and_the_look_without_a_helper(self):
        lua, g = client()
        lua.execute(DUE_WORLD)
        lua.execute('env.Helper.playerInfoConfigTimer=nil')
        self.assertFalse(lua.eval("X4LAN_UI_TRADE.due_refresh(env,log,3,77)"))
        self.assertIn('UI_TRADE_DUE_REFRESH tick=77 slot=3 timer=none', values(g.logs))
        lua.execute('DUE_BUILD=250;env.Helper=nil')
        self.assertEqual(lua.eval('look()'), 'due=none real=250 trade=0 build=250 display=- drawn=-')
        self.assertFalse(lua.eval("X4LAN_UI_TRADE.due_refresh(env,log,1,78)"))

    def test_the_look_is_a_script_op_of_the_clients_own_view(self):
        lua, g = client()
        lua.execute(DUE_WORLD)
        self.assertTrue(lua.eval('X4LAN_UI_TRADE.SCRIPT_OPS.trade_due'))
        self.assertTrue(lua.eval('X4LAN_UI_REPLAY_CORE.SCOPED.trade_due'))
        lua.execute("DUE_TRADE=900;out=X4LAN_UI_TRADE.script_call({1,'trade_due'},tools)()")
        self.assertEqual(g.out, 'due=shown real=900 trade=900 build=0 display=900 drawn=ok')

    def test_the_look_names_every_offer_as_a_click_and_asks_for_it_as_the_apply(self):
        lua, g = client()
        lua.execute('''
          env.GetClusters=function() return {'c'} end
          env.GetSectors=function() return {'s'} end
          env.GetContainedStations=function() return {env.ConvertStringToLuaID('300')} end
          env.GetWareExchangeTradeList=function() return EXCHANGE or {} end
          look=function(op,ship) return X4LAN_UI_TRADE.script_call({1,op,ship},{env=env,own_slot=2,slot_lua=function(k) return env.ConvertStringToLuaID(k==2 and '200' or '100') end})() end''')
        self.assertTrue(lua.eval('X4LAN_UI_REPLAY_CORE.SCOPED.offers_name and not X4LAN_UI_REPLAY_CORE.SCOPED.offers_ask'))
        self.assertEqual(lua.eval("look('offers_ask')"), 'not_named')
        self.assertEqual(lua.eval("look('offers_name')"), 'stations=1 offers=2 mission=0 exchange=0 hidden=0 []')
        self.assertIn('click_parted/moved=0/0 [] world_parted/moved=- [-]', lua.eval("look('offers_ask')"))
        lua.execute("OFFERS['300'][2]=nil")
        self.assertIn('click_parted/moved=1/0 [1/ore/buy/0/0:1>0] world_parted/moved=1/0 [1/ore/buy/0/0:1>0]', lua.eval("look('offers_ask')"))
        self.assertIn('click_parted/moved=1/0 [1/ore/buy/0/0:1>0] world_parted/moved=0/0 []', lua.eval("look('offers_ask')"))
        lua.execute("OFFERS['300'][1].id='9009'")
        self.assertIn('click_parted/moved=1/1 ', lua.eval("look('offers_ask')"))
        # with a ship, also the exchange list between it and the station
        lua.execute("EXCHANGE={{id=env.ConvertStringToLuaID('300'),ware='ore',isbuyoffer=true,ismissionoffer=true}}")
        self.assertEqual(lua.eval("look('offers_name',2)"), 'stations=1 offers=1 mission=1 exchange=1 hidden=0 []')
        lua.execute('EXCHANGE=nil')
        self.assertIn('[1/ore/buy/1/1:1>0]', lua.eval("look('offers_ask',2)"))
        # what X4's page shows for that ship alone
        lua.execute('''local plain=env.GetTradeList
          env.GetTradeList=function(station,ship,known) local out=plain(station,ship,known)
            if ship then out[#out+1]={id=env.ConvertStringToLuaID('400'),ware='medicalsupplies',isbuyoffer=true,ismissionoffer=true} end;return out end''')
        self.assertIn('hidden=1 [1/medicalsupplies/buy/1]', lua.eval("look('offers_name',2)"))


PROBE_TRADE = uirep.PROBE_MOCK + r'''
  gate.ui_trade_pins=function() ui_calls[#ui_calls+1]='trade_pins';return TPINS or 1,TPINS and 'pins_ui_trade:288080' or nil end
  gate.ui_replay_local=function() return 0 end
  gate.ui_replay_push=function(op,hex) ui_calls[#ui_calls+1]='push:'..op;return 1 end
  gate.ui_trade_frame=function() return 'UITRADE_1:1,2' end
  gate.ui_trade_status=function() return 'ui_trade=live' end
  gate.ui_trade_money=function() return 0 end
  GetComponentData=function() return 'player' end
'''


class ProbeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import test_native_gate_pilot_stock as stock
        cls.stock = stock

    def clients(self, prelude=PROBE_TRADE, **extra):
        cfg = dict(native_gate_pilot_present=True, native_gate_runtime_ids=True, native_gate_ui_replay=['travel', 'trade'])
        cfg.update(extra)
        return [self.stock.StockClient(k, slots_all=True, prelude=prelude, **cfg) for k in (1, 2)]

    def test_join_provider_restores_coop_trade_history_before_the_next_full_digest(self):
        join = (ROOT/'tools/dev/native_gate_join_core.lua').read_text(encoding='utf-8')
        clients = self.clients(prelude=PROBE_TRADE+'\n'+join)
        # StockClient reloads the interface. Its first tick installs the game's
        # provider, replacing the one used before loading the save.
        inputs = self.stock.run(clients, 1)[1]
        for c in clients:
            c.lua.execute('''
              local provider=X4LAN_JOIN_CORE.providers.trade_orders
              assert(provider.save()=='v1:')
              provider.restore('v1:'..string.rep('f',64))
            ''')
        for c in clients:
            c.tick(2, inputs)
            self.assertEqual(c.errors(), [])
            self.assertIn('|UIORDER_1:'+'f'*64, c.values('hashes')[-1])

    def test_the_family_arms_with_its_pins_first_and_joins_the_receipt(self):
        clients = self.clients()
        self.stock.run(clients, 13)
        for c in clients:
            self.assertEqual(c.errors(), [], c.values('logs')[-3:])
            calls = c.values('ui_calls')
            self.assertLess(calls.index('trade_pins'), calls.index('arm:1025'))
            logs = c.values('logs')
            self.assertTrue(any('UI_TRADE_PINS ok=1' in line for line in logs))
            self.assertTrue(any('UI_REPLAY_ARMED' in line and 'families=1025' in line for line in logs))
            self.assertTrue(any('UITRADE_1:1,2' in data for data in c.values('hashes')))

    def test_refusals(self):
        for extra, prelude, why in ((dict(), 'TPINS=0', 'pins_ui_trade:288080'),
                                    (dict(native_gate_ui_trade_fund=0), '', 'native_gate_ui_trade_fund'),
                                    (dict(native_gate_ui_replay=['travel'], native_gate_ui_trade_fund=100), '', 'native_gate_ui_trade_fund')):
            with self.subTest(why=why):
                c = self.clients(prelude=PROBE_TRADE+prelude, **extra)[0]
                self.assertTrue(any(why in line for line in c.errors()), c.values('logs')[-3:])

    def test_without_the_family_nothing_is_asked(self):
        c = self.clients(native_gate_ui_replay=['travel'])[0]
        self.assertNotIn('trade_pins', c.values('ui_calls'))


class OptionTests(unittest.TestCase):
    def test_rules(self):
        failures = uirep.failures
        cfg = uirep.stock_config
        self.assertEqual(failures(cfg(native_gate_ui_replay="{'trade'}")), [])
        self.assertEqual(failures(cfg(native_gate_ui_replay="{'travel','trade'}", native_gate_ui_trade_fund='50000')), [])
        for rule, override in (('native_gate_ui_trade_fund needs native_gate_ui_replay', dict(native_gate_ui_trade_fund='50000')),
                               ('native_gate_ui_trade_fund needs the trade family', dict(native_gate_ui_replay="{'travel'}", native_gate_ui_trade_fund='50000')),
                               ('native_gate_ui_trade_fund needs the trade family', dict(native_gate_ui_replay='true', native_gate_ui_trade_fund='50000')),
                               ('native_gate_ui_trade_fund must be whole credits 1..1000000000', dict(native_gate_ui_replay="{'trade'}", native_gate_ui_trade_fund='0')),
                               ('native_gate_ui_trade_fund must be whole credits 1..1000000000', dict(native_gate_ui_replay="{'trade'}", native_gate_ui_trade_fund='1.5'))):
            self.assertIn(rule, failures(cfg(**override)), override)

    def test_builder(self):
        lines = uirep.BuilderTests().lines('--ui-replay', 'travel,trade')
        self.assertIn("X4LAN_CONFIG.native_gate_ui_replay = {'travel','trade'}", lines)


if __name__ == '__main__':
    unittest.main()
