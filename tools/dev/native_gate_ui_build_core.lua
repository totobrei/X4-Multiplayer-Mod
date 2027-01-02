-- UI replay families 'build' and 'assets', Lua half (native_gate_ui_replay lists them, default off; they need
-- native_gate_ui_guard; src/native/engine/presentation/ui/menus/ui_build.h, reports/LOCKSTEP-UI-BUILD-20261101.txt).
-- The native half claims the stock FFI entries (AddBuildTask6, the plots, crew, ships, mods) at the guard's hooks and
-- keeps one batch per frame of this client's slot. This half adds what is Lua: SetComponentName, and inside a commit
-- scope (a stock menu function that pays and builds in one click) the money calls and the shipyard's repair signal, as
-- records of the same batch, in call order. It runs whole batches at their apply (every client, the probe's frame), the
-- Lua records through the stock functions, and adds the families' receipt. Pure Lua; the engine is injected.
X4LAN_UI_BUILD_CORE={}
local K=X4LAN_UI_BUILD_CORE
local function pack(...) return {n=select('#',...),...} end   -- LuaJIT without the 5.2 extensions has no table.pack
K.FAMILY={build=4096,assets=8192}   -- players/input/pilot_inputs.h UIREP_FAMILY_BUILD / _ASSETS
K.OP_PART=0x50                      -- presentation/ui/replay/ui_replay.h UIBUILD_OP_PART: a part of a batch
-- Lua records by their wire number (presentation/ui/menus/ui_build.h uibuild_lua_family) and the family each belongs to.
-- Entry 5 is a condition for a group of calls, never a game global.
K.LUA={'TransferPlayerMoneyTo','TransferMoneyToPlayer','SetComponentName','SignalObject','ShipModOffer'}
K.LUA_FAMILY={'build','build','assets','build','assets'}
K.REPAIR_SIGNAL='repairs_initiate'   -- SignalObject(shipyard, 'repairs_initiate', ship, ...): md build.shiptrader repairs
-- Commit scopes: inside these stock menu functions money moves (and the repair signal goes) as part of the batch the
-- function's build calls make. Outside them the money calls are left to whatever else handles them (the trade family,
-- else the UI guard refuses them).
K.SCOPES={
 ShipConfigurationMenu={'buttonConfirm','buttonInstallMod'},                          -- buy, upgrade, repair; a mod at a shipyard
 StationConfigurationMenu={'buttonConfirmMoney','buttonSetMoneyToEstimate','buttonBuyPlot','buttonConfirm'},   -- budget, plot, plan
 MapMenu={'buttonBuyPlot','buttonSellShips','selectCV'},                              -- the plot, selling ships, hiring a builder
 InteractMenu={'buttonDeployToStation'},                                              -- hiring a builder (or sending the own one)
}
-- Station construction (reports/LOCKSTEP-UI-CONSTRUCT-20261101.txt) and, for own companies, a ship's purchase, upgrade,
-- repair, sale and equipment/paint mods: these scopes are open to every slot in factions mode too (the native half runs
-- their records in the slot's faction scope, the trade family's; without it they are refused); every other scope stays
-- slot 1's there and refuses the click for slots 2+ before anything runs.
K.CONSTRUCTION={['ShipConfigurationMenu.buttonConfirm']=true,['ShipConfigurationMenu.buttonInstallMod']=true,['MapMenu.buttonSellShips']=true,['script.buy']=true,['script.sell']=true,['script.repair']=true,['StationConfigurationMenu.buttonConfirmMoney']=true,['StationConfigurationMenu.buttonSetMoneyToEstimate']=true,
 ['StationConfigurationMenu.buttonBuyPlot']=true,['StationConfigurationMenu.buttonConfirm']=true,['MapMenu.buttonBuyPlot']=true,
 ['MapMenu.selectCV']=true,['InteractMenu.buttonDeployToStation']=true,
 ['script.plan']=true,['script.budget']=true,['script.hire']=true,['script.cancel']=true}
-- Hiring a builder: the fee is a record of this family, the order the order families' events (the map: RemoveAllOrders,
-- CreateDeployToStationOrder, SetOrderParam, EnableOrder; the interact menu: RemoveAllOrders2, CreateOrder). Without the
-- families the order needs the click is refused whole (a fee without its order would buy nothing).
K.HIRE={['MapMenu.selectCV']={'orders','queue'},['InteractMenu.buttonDeployToStation']={'orders'},['script.hire']={'orders','queue'}}
K.ORDER_FAMILY={orders=4,queue=128,trade=1024,faction=32768}   -- players/input/pilot_inputs.h UIREP_FAMILY_ORDERS / _QUEUE / _TRADE / _FACTION
-- The order entries native_gate_pilot_block_orders would refuse, opened when their calls are all captured.
K.UNBLOCK={['MapMenu.orderDeployToStation']={'orders','queue'},['InteractMenu.orderDeployToStation']={'orders'},
 -- "Assign Role" of the interact menu (a ship becomes a station's trader, miner or defender, or a ship's wingman):
 -- ResetOrderLoop, CreateOrder "AssignCommander", its SetOrderParam calls, EnableOrder, AdjustOrder, all captured by
 -- the two order families. Until 18 Nov the entry was refused: the click on a subordinate group did nothing in a
 -- session (run mg2). The branches that make other calls stay refused (K.GUARDS).
 ['InteractMenu.buttonAssignCommander']={'orders','queue'},['InteractMenu.orderAssignCommander']={'orders','queue'},
 -- "Remove Assignment" (the interact menu's entry of an assigned ship, the map's subordinate list): RemoveCommander2 is
 -- a claim of the faction family, the default Wait order after it (CreateOrder, EnablePlannedDefaultOrder) the queue
 -- family's. Refused until 18 Nov: the click did nothing in a session.
 ['InteractMenu.buttonRemoveAssignment']={'orders','queue','faction'},['MapMenu.buttonRemoveAssignment']={'orders','queue','faction'},
 -- "Change assignment" of the interact menu (a wing's ships get another role or another group): an AssignCommander
 -- order per ship, the order families'; the group's own role (SetSubordinateGroupAssignment) is a claim of the faction
 -- family since 19 Nov, as are the group's switches and a fleet's name. Refused until then.
 ['InteractMenu.buttonChangeAssignment']={'orders','queue','faction'},
 -- The same two of a fleet unit, a lost ship that waits to be built again (lost ship replacement; refused until 30 Dec).
 ['InteractMenu.buttonAssignFleetUnitCommander']={'orders','queue','faction'},
 ['InteractMenu.buttonChangeFleetUnitAssignment']={'orders','queue','faction'},
 -- The formation of a wing, in both menus: a claim of the faction family, whose apply gives it to the wing (refused until 30 Dec).
 ['InteractMenu.buttonFormationShape']={'faction'},['MapMenu.dropdownBehaviourFormation']={'faction'}}
-- Entries opened above whose other branches make calls nothing captures: refused there, by what the menu holds at the
-- click. Where the gate has no claim of their calls (the native Linux one), the position defence assignment
-- (Helper.setIntersectorDefence: SetSubordinateGroupProtectedLocation) and a fleet unit
-- (SetFleetUnitSubordinateGroupAssignment, AddFleetUnitSubordinate, SetFleetUnitCommander, ReassignControllableToFleetUnit).
function K.fleet_units() local F=X4LAN_UI_FACTION;return type(F)=='table' and F.whole==true end
function K.fleet_unit(menu,assignment)
 if K.fleet_units() then return end
 return assignment=='positiondefence' and 'position_defence' or 'fleet_unit'
end
function K.formation() if not K.fleet_units() then return 'formation' end end
K.GUARDS={
 MapMenu={dropdownBehaviourFormation=K.formation},
 InteractMenu={buttonFormationShape=K.formation,buttonAssignFleetUnitCommander=K.fleet_unit,buttonChangeFleetUnitAssignment=K.fleet_unit,
 buttonAssignCommander=function(menu,assignment)
  if menu.fleetunit or K.fleet_units() then return K.fleet_unit(menu,assignment) end
  if assignment=='positiondefence' then return 'position_defence' end
 end,
 buttonChangeAssignment=function(menu,assignment)
  if menu.fleetunit or K.fleet_units() then return K.fleet_unit(menu,assignment) end
  if assignment=='positiondefence' then return 'position_defence' end
  if type(menu.shipswithcurrentcommander)=='table' and #menu.shipswithcurrentcommander>0 then return end
  if type(menu.groupShips)=='table' and #menu.groupShips>0 then
   for _,entry in ipairs(menu.groupShips) do if not entry.component then return 'fleet_unit' end end
   return
  end
  -- one ship: a commander that is a fleet unit takes calls nothing captures (SetFleetUnitSubordinateGroupAssignment,
  -- ReassignControllableToFleetUnit); a commander that cannot be read is refused as one
  local ok,unit=pcall(function() return tonumber(require('ffi').C.GetCommander(menu.componentSlot.component,0).fleetunitid) end)
  if not ok or unit~=0 then return 'fleet_unit' end
 end},
}
K.NOTICE_TICKS=90
-- A claim that names another player's ship (why=other_slot_ship: rename, sell, store, upgrade, mod of that player's own
-- ship; a crew change on a ship another player is at the controls of, in coop only that) is refused with its own line:
-- a player's report of 18 Dec (captains could not be reassigned) saw only the general one.
K.OTHER_SHIP_REFUSED="Multiplayer: that ship is another player's, or another player is at its controls - nothing happened."
-- Long transfers (lockstep_ui_build.h uibuild_long, native_gate_ui_build_long): a batch of at least K.SEND_NOTICE_PARTS
-- parts (a large station plan: one part a step) tells its sender that it is being sent, at the start and every
-- K.SEND_NOTICE_TICKS steps with the parts arrived; a batch dropped on the way (the check, the stall sweep) tells it that
-- nothing happened. The plan's menu wait (K.plan_wait) is kept one second longer for every K.SEND_STEPS_PER_S parts.
-- The owner's report of 19 Dec (player 2): 'there shouldn't be a banner when i send a station plan it should just work':
-- X4 shows nothing while a plan is sent for player 1, so a plan on its way is silent for every player (rows only:
-- UI_BUILD_SENDING / UI_BUILD_SENDING_PART / UI_BUILD_SENT); K.SEND_NOTICES (tests only) brings the old lines back. Only a
-- plan that truly did not arrive (K.SEND_LOST) or that cannot be sent at all (K.LONG_TOO_LARGE) is told.
K.SEND_NOTICES=false
K.SEND_NOTICE_PARTS=8
K.SEND_NOTICE_TICKS=150
K.SEND_STEPS_PER_S=5
function K.sending_text(arrived,parts)
 if arrived<=0 then
  return 'Multiplayer: sending this station plan to the other players ('..parts..' parts) - it is built on every PC once all of it has arrived.'
 end
 return 'Multiplayer: sending this station plan to the other players: part '..arrived..' of '..parts..'.'
end
K.SEND_LOST='Multiplayer: the station plan did not reach the other players whole - nothing happened. Confirm it again.'
-- A part's sequence and index (lockstep_ui_build.h: seq u8, then index and count of 1 byte each, 2 when transfers
-- are long). The sender cuts a batch's parts where each step's room falls (the replay's take grows a part into the
-- room it has), so parts differ in size; their count, indices and joined bytes do not. nil for a malformed head.
function K.part_head(hex,long)
 local w=long and 2 or 1
 if type(hex)~='string' or #hex<2*(1+2*w) or not hex:match('^%x+$') then return nil end
 local index=tonumber(hex:sub(3,4),16)
 if long then index=index+256*tonumber(hex:sub(5,6),16) end
 return tonumber(hex:sub(1,2),16),index
end
-- Long transfers keep bounds for memory only (lockstep_ui_build.h UIBUILD_BATCH_CAP, UIBUILD_STRINGS_CAP, UIBUILD_RECORDS_CAP;
-- lockstep_ui_construct.h UICONS_ENTRIES_CAP), far above any station: a change over them says the numbers.
K.LONG_TOO_LARGE='Multiplayer: that station change is larger than multiplayer can send (at most 8192 modules, 16384 names, 255 calls and 512 KiB in one go) - nothing happened.'
K.SALE_REFUSED='Multiplayer: ship sale cancelled. Check the owner and selected ships.'
K.SALE_INCOMPLETE='Multiplayer: the ship sale could not be sent in full. Nothing was sold. Check the selection or sell fewer ships.'
K.CANCEL_GONE='Multiplayer: the order is no longer in the queue - nothing was cancelled.'
K.CANCEL_REFUSED='Multiplayer: X4 did not cancel one or more of the requested orders.'
-- Another player's ship (a slot ship of a slot other than `slot`; p.slot_ships() -> {decimal=slot}): the native half's
-- uibuild_other_ship for the Lua records. A value that is no component is no ship.
function K.other_ship(p,id,slot)
 if not p.slot_ships or id==nil then return false end
 local ok,text=pcall(function()
  local kind=type(id)
  if kind=='number' then return string.format('%.0f',id) end
  if kind~='cdata' then id=p.env.ConvertIDTo64Bit(id) end
  return (tostring(id):gsub('ULL$',''))
 end)
 local other=ok and p.slot_ships()[text]
 return other~=nil and other~=false and other~=slot
end
-- What a stock menu does right after its commit call assumes the call has happened. Here it happens a few ticks later,
-- at the apply, on every client. So the menu's own follow-up is held back at the click (K.AFTER) and made at the apply
-- on the clicking player's client (K.applied below): without this the station menu reloaded the plan 0.1 s after
-- Confirm, before the commit had landed, and showed the station without the modules just confirmed (run sb1, 17 Nov).
K.AFTER={
 -- Confirm module changes: the menu's timed reload of the station's plan waits for the apply
 ['StationConfigurationMenu.buttonConfirm']=function(menu,S) menu.updatePlan=nil;S.plan_pending=true;K.plan_wait(S,menu) end,
}
-- Confirm presses while this player's own long batch is still on its way (S.sending: a large station plan, one part a
-- step): the owner's game of 19 Dec, player 2: 13 presses of the same 129-module plan = 13 whole sends of 118 parts
-- each, one after another (about 70 s of queue). Now a press whose menu plan equals the one on its way sends nothing
-- (UI_BUILD_CONFIRM_SAME); a press with another plan is held, the latest wins, and goes out as this player's click once
-- the one on its way has landed or was lost (UI_BUILD_CONFIRM_HELD / _SENT), or at once when the menu closes. Only the
-- sender decides; what goes out is the stock Confirm's batch as before, applied at the same step on every client.
K.HOLD={['StationConfigurationMenu.buttonConfirm']=true}
K.HOLD_CLOSE={StationConfigurationMenu='cleanup'}
K.PLAN_TEXT_MAX=200000
K.CONFIRM_LOST='Multiplayer: your last change to the station plan was not sent (the station menu was closed before the plan sent before it had arrived) - open the station and press Confirm again.'
-- The menu's plan (menu.constructionplan, with its loadouts) as one canonical text; nil and why when it holds a value
-- that has no canonical text (a function, a userdata): then a press is never taken for the same plan.
function K.plan_text(menu)
 local plan=type(menu)=='table' and menu.constructionplan
 if type(plan)~='table' then return nil,'no_plan' end
 local out,n,open={},0,{}
 local function put(s) n=n+1;out[n]=s;if n>K.PLAN_TEXT_MAX then error('size',0) end end
 local function less(a,b) local ta,tb=type(a),type(b);if ta~=tb then return ta<tb end;return a<b end
 local function walk(v,depth)
  local t=type(v)
  if t=='number' then put(string.format('%.17g',v))
  elseif t=='string' then put('s'..#v..':'..v)
  elseif t=='boolean' then put(v and 'T' or 'F')
  elseif t=='table' then
   if depth>10 or open[v] then error('shape',0) end
   open[v]=true
   local keys={}
   for k in pairs(v) do
    local kt=type(k)
    if kt~='string' and kt~='number' then error('key',0) end
    keys[#keys+1]=k
   end
   table.sort(keys,less)
   put('{')
   for _,k in ipairs(keys) do walk(k,depth+1);walk(v[k],depth+1) end
   put('}')
   open[v]=nil
  else error(t,0) end
 end
 local ok,why=pcall(walk,plan,0)
 if not ok then return nil,tostring(why) end
 return table.concat(out,'|',1,n)
end
-- At a press of a held function (the wrapper, a local phase): true when the press is taken here (held or the same).
function K.confirm_hold(S,menu,scope,args)
 local p=S.p
 local station=K.menu_station(p,menu)
 -- A dirty editor is still showing its old map. The native capture would otherwise
 -- stamp that draft with the *current* station base and allow it to replace a peer's work.
 local draft=S.old_draft
 if draft and draft.menu==menu and draft.station==station and menu.haschanges then
  local fp=p.gate.ui_build_planned(station)
  if fp and fp~=draft.base then
   p.log('UI_BUILD_CONFIRM_STALE tick='..tostring(S.tick)..' station='..station..' base='..draft.base..' planned='..fp)
   if p.notify then pcall(p.notify,'Multiplayer: another pilot changed this station. Cancel your module changes to load the new plan before confirming.') end
   return true
  end
 end
 local text=K.plan_text(menu)
 if S.confirm_release or not S.sending then
  S.last_plan={station=station,text=text}
  return false
 end
 local log=p.log or function() end
 if text and S.last_plan and S.last_plan.station==station and S.last_plan.text==text then
  if S.confirm_held then log('UI_BUILD_CONFIRM_UNHELD tick='..tostring(S.tick or '-')..' station='..tostring(station)) end
  S.confirm_held=nil   -- the latest press wins: the plan on its way
  log('UI_BUILD_CONFIRM_SAME tick='..tostring(S.tick or '-')..' station='..tostring(station)..' seq='..tostring(S.sending.seq))
  return true
 end
 S.confirm_held={menu=menu,scope=scope,station=station,args=args,at=S.tick}
 log('UI_BUILD_CONFIRM_HELD tick='..tostring(S.tick or '-')..' station='..tostring(station)..' seq='..tostring(S.sending.seq)..
  ' same='..(text and 'no' or 'unknown'))
 return true
end
-- The held press goes out (how: 'landed' from the frame, 'close' from the menu's close): as this player's click.
function K.confirm_release(S,how)
 local p=S.p
 local h=S.confirm_held
 S.confirm_held=nil
 if not h then return end
 local log=p.log or function() end
 local m=h.menu
 if how~='close' and (K.shown_menu(p,m.name)~=m or K.menu_station(p,m)~=h.station) then
  log('UI_BUILD_CONFIRM_DROPPED tick='..tostring(S.tick or '-')..' station='..tostring(h.station)..' why=menu_gone')
  if p.notify then pcall(p.notify,K.CONFIRM_LOST) end
  if p.replay and p.replay.say then p.replay.say(K.CONFIRM_LOST,'build_refused') end
  return
 end
 local fn=m[h.scope:match('%.(.+)$')]
 S.confirm_release=true
 local ok,a,b
 if how=='close' and p.gate.ui_replay_local()==1 then ok,a=pcall(fn,unpack(h.args,1,h.args.n))
 else ok,a,b=pcall(K.as_click,p,fn,unpack(h.args,1,h.args.n)) end
 S.confirm_release=nil
 log('UI_BUILD_CONFIRM_SENT tick='..tostring(S.tick or '-')..' station='..tostring(h.station)..' how='..how..
  ' ok='..tostring(ok)..(ok and a==false and (' why='..tostring(b)) or '')..(not ok and (' why='..tostring(a)) or ''))
end
-- The stock struct layouts the native half reads and builds: size and the offsets it relies on (the menus' ffi.cdef;
-- a difference refuses the arming, a type no menu declared yet is only reported).
K.LAYOUTS={
 {'UILoadout2',184,{weapons=0,numweapons=8,turrets=16,shields=32,engines=48,turretgroups=64,shieldgroups=80,ammo=96,units=112,software=128,
   numsoftware=136,thruster=144,numcrew=160,crew=168,hascrewexperience=176}},
 {'UILoadoutMacroData2',48,{macro=0,upgradetypename=8,slot=16,optional=24,weaponsetting=32}},
 {'UILoadoutGroupData2',48,{macro=0,path=8,group=16,count=24,optional=28,weaponsetting=32}},
 {'UILoadoutWeaponSetting',16,{ammomacroname=0,weaponmode=8}},
 {'UILoadoutAmmoData',16,{macro=0,amount=8,optional=12}},
 {'UILoadoutSoftwareData',8,{ware=0}},
 {'UILoadoutVirtualMacroData',16,{macro=0,optional=8}},
 {'UILoadoutCrewData',16,{roleid=0,count=8,optional=12}},
 {'CrewTransferInfo2',48,{removed=0,numremoved=8,added=16,numadded=24,transferred=32,numtransferred=40}},
 {'CrewTransferContainer2',32,{newroleid=0,seed=8,amount=16,price=24}},
 {'CrewTransferContainer',24,{newroleid=0,seed=8,amount=16}},
 {'AddBuildTask6Container',40,{blacklists=0,numblacklists=8,fightrules=16,numfightrules=24,paintmodwareid=32}},
 {'BlacklistTypeID',16,{id=0,type=8}},
 {'FightRuleTypeID',16,{id=0,type=8}},
 {'GenericActor',24,{entity=0,personcontrollable=8,personseed=16}},
 {'UICrewExchangeResult',24,{reason=0,person=8,partnerperson=16}},
 {'UIPosRot',24,{x=0,y=4,z=8,yaw=12,pitch=16,roll=20}},
 {'Coord3D',12,{x=0,y=4,z=8}},
 -- the station plan's module loadouts (presentation/ui/menus/ui_construct.h: GetConstructionMapItemLoadout2 and X4's converter)
 {'UILoadout',160,{weapons=0,numweapons=8,turrets=16,shields=32,engines=48,turretgroups=64,shieldgroups=80,ammo=96,units=112,software=128,
   numsoftware=136,thruster=144}},
 {'UILoadoutMacroData',32,{macro=0,upgradetypename=8,slot=16,optional=24}},
 {'UILoadoutGroupData',32,{macro=0,path=8,group=16,count=24,optional=28}},
 {'UILoadoutCounts',36,{numweapons=0,numturrets=4,numshields=8,numengines=12,numturretgroups=16,numshieldgroups=20,numammo=24,numunits=28,numsoftware=32}},
}
-- A stock menu function called from the probe's own frame runs where the menu's own calls run: inside this client's
-- presentation scope (p.present; the probe's frame is outside it, there X4's player and player faction are player 1's
-- on every client, and a list drawn from there would be player 1's).
function K.viewed(p,fn,...)
 local opened=p.present and p.present(true) or false
 local results=X4LAN_UI_REPLAY_CORE.held(p.env or {},fn,...)   -- a frame of ours stays under it (X4's restricted functions)
 if opened then p.present(false) end
 if not results[1] then error(results[2],0) end
 return results[2]
end
-- A stock menu function that may PAY, called from the probe's own frame, runs as this player's click (the replay core's
-- S.click form): outside the probe's frame, in this client's presentation scope, so what it allocates is this client's
-- and a claimed call in it is captured: one batch, applied on every client at the same tick, in the slot's order.
-- The stock Helper.getPlotData pays a plot in space nobody owns by itself (C.PayBuildPlotSize when the plot is bigger
-- than what was bought); run from the probe's frame it paid on the clicking client alone, inside its presentation:
-- the MD cue of the paid plot event was refused into the slot's scope and stopped that client with 161 (12 Dec, the
-- owner's game: player 2 placed a plot in space nobody owns and its game froze); for player 1 it would be a desync.
-- When the call would not be captured (no local mark, inside an apply) nothing runs: true and the results, or false, why.
function K.as_click(p,fn,...)
 local gate=p.gate
 if not p.local_mark or not gate or not gate.ui_replay_local then return false,'no_local_mark' end
 p.local_mark(0)
 local opened=p.present and p.present(true) or false
 local results
 if (p.own_slot or 1)>1 and not opened then results={n=2,false,'no_player_scope'}
 elseif gate.ui_replay_local()==1 then results=X4LAN_UI_REPLAY_CORE.held(p.env or {},fn,...)
 else results={n=2,false,'not_local'} end
 if opened then p.present(false) end
 p.local_mark(1)
 return unpack(results,1,results.n)
end
-- A stock menu's table by name, when it is on screen.
function K.shown_menu(p,name)
 for _,menu in ipairs(p.menus and p.menus() or {}) do
  if type(menu)=='table' and menu.name==name then return menu.shown and menu or nil end
 end
end
-- The build receipt and the general replay counter can both request a redraw before the
-- assigned builder is visible. Keep one pending request for the page it came from.
function K.station_refresh(S,m,when)
 if m.haschanges or m.loadoutMode then
  S.station_deferred={menu=m,container=m.container}
 else
  S.station_deferred=nil
  m.refresh=m.refresh or when
 end
end
-- The builders of the open station page. The stock page counts them only while it is drawn, and it opens again in the click
-- that sends one. In a session the order lands some steps later, and X4 notes the ship as this station's builder only in the
-- first turn of its order's script, which no call tells us: the page went on saying that there is none, and the player hired
-- a second one for the fee once more (a player's game, 28 Dec: two ships, 100,000). Asked each frame, drawn once for a new
-- number: one more, one less, by whoever.
function K.builders_frame(S,p,tick)
 local m=K.shown_menu(p,'StationConfigurationMenu')
 local list=m and m.constructionvessels
 if type(list)~='table' or not m.buildstorage or m.buildstorage==0 or m.activatemap then S.builders_drawn=nil;return end
 -- A pending plan or loadout must survive the redraw. A redraw already due needs no second request.
 if m.noupdate or m.haschanges or m.loadoutMode or m.updatePlan or m.contextMenuMode or m.contextMode or m.holomap==0 then return end
 local elapsed=p.env.getElapsedTime and p.env.getElapsedTime() or 0
 if m.refresh and m.refresh<=elapsed then return end
 local now=K.viewed(p,function() return tonumber(p.C.GetNumAssignedConstructionVessels(m.buildstorage)) end)
 if not now then return end
 if now==#list then S.builders_drawn=nil;return end
 local key=tostring(m.buildstorage)..':'..tostring(now)
 if S.builders_drawn==key then return end
 S.builders_drawn=key
 m.refresh=elapsed-1
 p.log(string.format('UI_BUILD_BUILDERS tick=%s shown=%d now=%s',tostring(tick),#list,tostring(now)))
end
-- The station overview (Logical Station Overview) draws its open node, or the whole chart, right after each of its
-- calls (a ticked box, Confirm of the account, the trade wares): in a session the call lands a few ticks later, so the
-- menu drew the state from before it: "Automatic pricing" stayed ticked and no price slider came, although the
-- override was set on every client (run mg2, 18 Nov). The menu's own draw functions are noted (wrapped once); when a
-- station call of this client's own player lands shortly after such a draw, the menu draws again, by its own flags.
-- A slider's own steps make no draw in the stock menu and make none here (a draw would take the slider from the hand).
-- 'Shortly' in seconds or in steps of the game: a call lands a few steps after it was made (3 to 8, 26 seen on a slow line),
-- but an autosave stops the steps for seconds, and a page not drawn then kept a button that did the opposite (test game,
-- 29 Dec: 'create' behind a save of 4.2 s, so the next click made the offer again instead of taking it away).
K.OVERVIEW_WINDOW=0.75
K.OVERVIEW_STEPS=40
function K.overview_frame(S,p,R,now,tick)
 local menu=K.shown_menu(p,'StationOverviewMenu')
 if not menu then return end
 if not menu.x4lan_draw_noted then
  menu.x4lan_draw_noted=true
  for _,name in ipairs({'updateExpandedNode','display'}) do
   local orig=menu[name]
   if type(orig)=='function' then
    menu[name]=function(...)
     local t=p.env.getElapsedTime and p.env.getElapsedTime() or 0
     if name=='display' then S.overview_whole,S.overview_whole_at=t,S.overview_tick else S.overview_node,S.overview_node_at=t,S.overview_tick end
     return orig(...)
    end
   end
  end
 end
 S.overview_tick=tick
 K.overview_limits(S,p)
 if S.limits and K.limits_sweep(S.limits,p) then pcall(K.limits_shown,S.limits,p,menu) end
 if not R or R.applied_station==S.station_seen then return end
 S.station_seen=R.applied_station
 if S.limits then pcall(K.limits_shown,S.limits,p,menu) end
 local function shortly(drawn,at) return drawn and (now-drawn<K.OVERVIEW_WINDOW or tick and at and tick-at<=K.OVERVIEW_STEPS) end
 if shortly(S.overview_whole,S.overview_whole_at) then
  -- the chart's nodes are read by the menu's own setup, as its trade ware Confirm does before it draws
  if type(menu.setupFlowchartData)=='function' then K.viewed(p,menu.setupFlowchartData) end
  menu.refresh=true
 elseif shortly(S.overview_node,S.overview_node_at) then menu.refreshnode=now end
end
-- The limits and prices of the overview's open ware: X4's page reads them back right after its own call and once more in
-- every frame, and in two cases it also WRITES while it draws: a product that is bought too gets its buy limit set to the
-- value just read, a resource that is sold too its sell limit (Helper.onExpandLSOStorageNode). In X4 alone both are
-- without effect. In a session the call runs some ticks later, so
--  - the page's own write landed as "a call of mine", the page was drawn again (K.overview_frame) and wrote again, without
--    an end, and each round put the value from before over the one the player had chosen meanwhile (players' game on
--    0.29.5, 27 Dec: 1,187 buy limits of one player, the sliders jumped back all the time);
--  - a slider showed the old value until its call had run.
-- So, on this client's screen: a write the page makes while it draws goes out only when it changes something and no call of
-- this player for the same limit is on its way, and the value asked last is shown for K.LIMIT_KEEP seconds, by when its call has run (the world
-- holds the same value then) or was refused (the world's value shows again). Every slot's client alike.
-- A limit taken away (the page's 'remove offer') is such a call too: the page is drawn at once, still finds the offer, and
-- would write it back; X4 writes at least 1, so where the world's limit is 0 its value is never the one that stands.
K.LIMIT_KEEP=2
K.LIMITS={buy={set='setBuyLimit',clear='clearBuyLimit',get='GetContainerBuyLimit',has='HasContainerBuyLimitOverride',on='GetContainerWareIsBuyable',
  slider='slider1',show='updateSlider1',cell='LSOStorageNodeBuySlider'},
 sell={set='setSellLimit',clear='clearSellLimit',get='GetContainerSellLimit',has='HasContainerSellLimitOverride',on='GetContainerWareIsSellable',
  slider='slider2',show='updateSlider2',cell='LSOStorageNodeSellSlider'}}
K.LIMIT_ROWS={autostorageslider='stock',autobuylimitslider='buy',autoselllimitslider='sell',autobuypriceslider='buyprice',autosellpriceslider='sellprice'}
local function limit_now(p) return p.env.GetCurRealTime and p.env.GetCurRealTime() or p.env.getElapsedTime() end
local function limit_key(container,ware,kind) return tostring(container)..'|'..tostring(ware)..'|'..kind end
function K.limit_ask(L,p,container,ware,kind,value,cleared)   -- cleared: taken away, no value to show
 L.asked[limit_key(container,ware,kind)]=(value or cleared) and {value=tonumber(value),at=limit_now(p)} or nil
end
function K.limit_asked(L,container,ware,kind)
 local a=L.asked[limit_key(container,ware,kind)]
 return a and a.value
end
-- true: a value asked for is no longer kept
function K.limits_sweep(L,p)
 if not next(L.asked) then return false end
 local t,over=limit_now(p),false
 for key,a in pairs(L.asked) do if t-a.at>K.LIMIT_KEEP or t<a.at then L.asked[key]=nil;over=true end end
 return over
end
-- The page's node (its two marks) with the values asked last.
function K.limits_node(L,node,container,ware)
 if type(node)~='table' or type(node.properties)~='table' then return end
 for kind,d in pairs(K.LIMITS) do
  local value=K.limit_asked(L,container,ware,kind)
  if value and (tonumber(node.properties[d.slider]) or -1)>=0 then
   node[d.show](node,math.max(0,math.min(tonumber(node.properties.max) or value,value)))
   L.shown=L.shown+1
  end
 end
end
-- A call of this player has landed, or a value asked for is no longer kept: the two limit sliders of the open table take the
-- world's values (a new storage level moves the automatic limits; X4 caps or refuses a limit) unless one was asked for
-- since; not while the player holds a slider.
function K.limits_shown(L,p,menu)
 if menu.noupdate or not p.env.SetSliderCellValue then return end
 local node=menu.expandedNode
 local data=type(node)=='table' and node.customdata and node.customdata.nodedata
 if not data or not L.container then return end
 for kind,d in pairs(K.LIMITS) do
  local cell=p.env.Helper[d.cell]
  if type(cell)=='table' and cell.ware==data.ware and cell.widget and cell.widget.id then
   local value=K.limit_asked(L,L.container,data.ware,kind) or tonumber(p.C[d.get](L.container,data.ware))
   p.env.SetSliderCellValue(cell.widget.id,math.max(0,math.min(tonumber(cell.widget.properties.max) or value,value)))
  end
 end
end
function K.overview_limits(S,p)
 local H=p.env.Helper
 if S.limits or type(H)~='table' or not p.C then return end
 for _,name in ipairs({'onExpandLSOStorageNode','updateLSOStorageNode','onSliderChangedLSOStorageNode','setBuyLimit','setSellLimit','clearBuyLimit',
  'clearSellLimit','slidercellStorageLevelOverride','slidercellStorageWarePriceOverride','checkboxStorageLevelOverride','checkboxStorageWarePriceOverride'}) do
  if type(H[name])~='function' then
   if not S.limits_missing then S.limits_missing=true;p.log('UI_OVERVIEW_LIMITS on=false missing='..name) end
   return
  end
 end
 for _,line in ipairs({'int32_t GetContainerBuyLimit(uint64_t,const char*);','int32_t GetContainerSellLimit(uint64_t,const char*);',
  'bool HasContainerBuyLimitOverride(uint64_t,const char*);','bool HasContainerSellLimitOverride(uint64_t,const char*);',
  'bool GetContainerWareIsBuyable(uint64_t,const char*);','bool GetContainerWareIsSellable(uint64_t,const char*);'}) do pcall(require('ffi').cdef,line) end
 local L={asked={},draws=0,kept=0,sent=0,shown=0}
 S.limits=L
 local held=X4LAN_UI_REPLAY_CORE.held
 for kind,d in pairs(K.LIMITS) do
  local set,clear=H[d.set],H[d.clear]
  H[d.set]=function(menu,container,ware,limit,...)
   if L.drawing then
    local C=p.C
    if L.asked[limit_key(container,ware,kind)] or (C[d.has](container,ware) and C[d.on](container,ware) and tonumber(C[d.get](container,ware))==tonumber(limit)) then
     L.kept=L.kept+1
     return
    end
    L.sent=L.sent+1
   end
   K.limit_ask(L,p,container,ware,kind,limit)
   return set(menu,container,ware,limit,...)
  end
  H[d.clear]=function(menu,container,ware,...)
   K.limit_ask(L,p,container,ware,kind,nil,true)
   return clear(menu,container,ware,...)
  end
 end
 local stock_level,stock_price=H.slidercellStorageLevelOverride,H.slidercellStorageWarePriceOverride
 H.slidercellStorageLevelOverride=function(menu,container,ware,value,...)
  if value then K.limit_ask(L,p,container,ware,'stock',value) end
  return stock_level(menu,container,ware,value,...)
 end
 H.slidercellStorageWarePriceOverride=function(container,ware,buying,value,...)
  if value then K.limit_ask(L,p,container,ware,buying and 'buyprice' or 'sellprice',value) end
  return stock_price(container,ware,buying,value,...)
 end
 local box_level,box_price=H.checkboxStorageLevelOverride,H.checkboxStorageWarePriceOverride
 H.checkboxStorageLevelOverride=function(menu,container,ware,...)
  K.limit_ask(L,p,container,ware,'stock',nil)
  return box_level(menu,container,ware,...)
 end
 H.checkboxStorageWarePriceOverride=function(menu,container,ware,row,buying,...)
  K.limit_ask(L,p,container,ware,buying and 'buyprice' or 'sellprice',nil)
  return box_price(menu,container,ware,row,buying,...)
 end
 local drag=H.onSliderChangedLSOStorageNode
 H.onSliderChangedLSOStorageNode=function(container,node,nodedata,index,value,...)
  if value and p.env.GetWareProductionLimit then   -- the value X4 sends: at least 1, at most the storage kept for the ware
   K.limit_ask(L,p,container,nodedata.ware,index==1 and 'buy' or 'sell',math.max(1,math.min(value,p.env.GetWareProductionLimit(container,nodedata.ware))))
  end
  return drag(container,node,nodedata,index,value,...)
 end
 local update=H.updateLSOStorageNode
 H.updateLSOStorageNode=function(menu,node,container,ware,...)
  if not next(L.asked) then return update(menu,node,container,ware,...) end
  local r=held(p.env,update,menu,node,container,ware,...)
  if not r[1] then error(r[2],0) end
  K.limits_node(L,node,container,ware)
  return unpack(r,2,r.n)
 end
 local expand=H.onExpandLSOStorageNode
 H.onExpandLSOStorageNode=function(menu,container,a,ftable,b,nodedata,...)
  L.draws,L.container,L.drawing=L.draws+1,container,true
  local r=held(p.env,expand,menu,container,a,ftable,b,nodedata,...)
  L.drawing=false
  if not r[1] then error(r[2],0) end
  if next(L.asked) and type(ftable)=='table' then
   for _,row in ipairs(ftable.rows or {}) do
    local kind=type(row.rowdata)=='string' and K.LIMIT_ROWS[row.rowdata]
    local value=kind and K.limit_asked(L,container,nodedata.ware,kind)
    local cell=value and row[1]
    if cell and cell.type=='slidercell' then
     cell.properties.start=math.max(tonumber(cell.properties.min) or 0,math.min(tonumber(cell.properties.max) or value,value))
     L.shown=L.shown+1
    end
   end
  end
  return unpack(r,2,r.n)
 end
 p.log('UI_OVERVIEW_LIMITS on=true')
end
-- After a batch of `slot` ran here (seen: what each record did), this client's open menus catch up; display only,
-- nothing here reaches the game. The station menu: a plan commit of this client's own player reloads the station's
-- plan (the stock menu's own timed reload, held back at the click); another player's commit does the same while this
-- player has no unconfirmed changes, and is told to this player when it has (its own Confirm would replace that plan
-- with one that does not hold the other player's modules). Money and builders: the plan side is drawn again. The
-- map's plot list: this player's new plot is selected as the stock map selects it when ReserveBuildPlot answers.
function K.applied(S,p,slot,seen,dropped)
 local own=slot==(p.own_slot or 1)
 local now=p.env.getElapsedTime and p.env.getElapsedTime() or 0
 local plan,other,plot,mod_changed=false,false,nil,false
 for _,what in ipairs(seen) do
  if what:find('^SetConstructionSequenceFromConstructionMap') then
   if own or not what:find(' skipped=',1,true) then plan=true end
  elseif what:find('^CancelConstruction') then plan=true
  elseif what:find('^ReserveBuildPlot=') then plot=what:match('^ReserveBuildPlot=(%d+)$')
  else
   other=true
   if not what:find(' skipped=') and (what:find('^Install%a*Mod') or what:find('^Dismantle%a*Mod') or what:find('^SetPaintModLocked')) then
    mod_changed=true
   end
   -- a plot was resized, paid or removed: the open menus read the plot again once the calls have stopped coming
   -- (a person holds a size arrow: every step is its own call, applied a few ticks after its click)
   if what:find('^ExtendBuildPlot') or what:find('^PayBuildPlotSize') or what:find('^RemoveBuildPlot') then
    S.plot_settle=now+0.4
    -- the paid check (K.plot_paid_check) once the burst has stopped, by ticks: every client at the same tick
    S.plot_paid_at=(S.tick or 0)+K.PLOT_PAID_TICKS
    if what:find('^ExtendBuildPlot=1') then S.plot_resizer=slot end
   end
  end
 end
 local shipcfg=K.shown_menu(p,'ShipConfigurationMenu')
 if shipcfg and mod_changed then
  pcall(K.viewed,p,function()
   if type(shipcfg.prepareModWares)=='function' then shipcfg.prepareModWares() end
   if type(shipcfg.getDataAndDisplay)=='function' then
    shipcfg.getDataAndDisplay(shipcfg.upgradeplan,shipcfg.crew,nil,nil,true)
   else
    shipcfg.refresh=true
   end
  end)
 end
 local station=K.shown_menu(p,'StationConfigurationMenu')
 if station then
  if plan then
   if own then S.plan_pending=nil end
   local id,task,base=K.plan_station(seen)
   K.plan_row(S,p,station,slot,seen)
   if id and not own and id~=K.menu_station(p,station) then   -- another player's plan of another station: this one is as it was
   elseif own and S.plan_waiting then                          -- the shared wait opened at the click reloads (K.plan_wait)
   elseif own or not K.keep_draft(S,p,station,id,task,base,dropped) then
    K.plan_settle_begin(S,p,station,slot,seen,now)
   end
  elseif other then K.station_refresh(S,station,now) end
 end
 local map=K.shown_menu(p,'MapMenu')
 if map and own and plot and plot~='0' and map.mode=='selectbuildlocation' and type(map.updatePlotData)=='function' then
  S.plot_select={slot=slot,plot=plot,menu=map,record=map.plotData}   -- selected as this player's click (K.plot_select)
 elseif map and map.infoTableMode=='plots' and (plot or other) and type(map.refreshInfoFrame)=='function' then
  map.over=true      -- the stock map's own "draw the info frame again" flag (updatePlotData sets it)
 end
 if own and plot and not (map and plot~='0' and map.mode=='selectbuildlocation') then
  K.plot_row(p,slot,plot,map,plot=='0' and 'no_plot' or not map and 'no_map' or 'mode_'..tostring(map.mode))
  if plot=='0' and p.notify then pcall(p.notify,'X4 could not reserve the new plot. Choose another location and try again.') end
 end
end
-- A placement that fails in the map can leave no event at all on the host. Record the
-- local attempt separately from the later reservation. Never retry a reservation here.
function K.watch_plot_pick(S,p,map)
 local select_target=map.onRenderTargetSelect
 if type(select_target)~='function' then return end
 map.onRenderTargetSelect=function(...)
  local d=map.plotData
  if map.mode~='selectbuildlocation' or not (d and d.active) then return select_target(...) end
  local results=X4LAN_UI_REPLAY_CORE.held(p.env,select_target,...)
  local status=not results[1] and 'error' or not d.active and 'placement_ended' or 'still_active'
  if status=='still_active' and map.holomap and map.holomap~=0 then
   local ok,valid=pcall(function() return p.C.IsCurrentBuildMapPlotValid(map.holomap) end)
   if ok and valid==false then status='invalid_location' end
  end
  p.log(string.format('UI_BUILD_PLOT_PICK tick=%s slot=%d sector=%s status=%s%s',tostring(S.tick),p.own_slot or 1,
    tostring(d.sector),status,results[1] and '' or ' why='..tostring(results[2])))
  if not results[1] then error(results[2],0) end
  return unpack(results,2,results.n)
 end
end
-- This player's new plot selected in the map, as the stock map selects it when ReserveBuildPlot answers: from the
-- families' part of the probe's frame (S.frame), right after the apply that landed it, as this player's click
-- (K.as_click: the stock plot record's own payment for space nobody owns is captured, every client pays once at its
-- apply). Not capturable: nothing selected, said in the row (the menu's own next update selects it).
function K.plot_select(S,p)
 local want=S.plot_select
 if not want then return end
 S.plot_select=nil
 local map=K.shown_menu(p,'MapMenu')
 if not (map and map.mode=='selectbuildlocation' and type(map.updatePlotData)=='function') then
  K.plot_row(p,want.slot,want.plot,map,not map and 'no_map' or 'mode_'..tostring(map.mode))
  return
 end
 -- A just-created plot can exist before it has a shared identity. X4's selection
 -- and redraw both try to pay it in unclaimed space. The build capture requires
 -- the nonzero check in the last four bytes of the reference (uirep_check_of).
 -- Wait for that check, without reserving again or replacing a newer selection.
 if want.wait and (map~=want.menu or map.plotData~=want.record or (map.plotData and map.plotData.active)) then
  K.plot_row(p,want.slot,want.plot,map,'selection_changed')
  return
 end
 if p.gate and p.gate.ui_replay_ref then
  local ref=p.gate.ui_replay_ref(want.plot)
  if not ref or ref:sub(-8)=='00000000' then
   want.wait=(want.wait or 0)+1
   if want.wait<=8 then S.plot_select=want
   else K.plot_row(p,want.slot,want.plot,map,'unmapped') end
   return
  end
 end
 local ok,why=K.as_click(p,function()
  map.updatePlotData(p.env.ConvertStringTo64Bit(want.plot),true)
  if type(map.refreshInfoFrame)=='function' then map.refreshInfoFrame() end
 end)
 K.plot_row(p,want.slot,want.plot,map,ok and 'selected' or 'unselected_'..(tostring(why):gsub('[^%w_]','_')))
end
-- The clicking client's row after its own new plot landed (a report of 12 Dec 2026: player 2 could not click the
-- Buy licence button, while the host's log held no row of that player's plot menu): every input of the stock map's
-- "Buy licence" button (menu_map.lua: active = placed and not fullypaid and isinownedspace and affordable) as this client's
-- menu holds it, and the wallet the menu compares. Log only: nothing reaches the game.
function K.plot_row(p,slot,plot,map,how)
 if not p.log then return end
 local d=map and type(map.plotData)=='table' and map.plotData or {}
 local money=p.env and p.env.GetPlayerMoney and select(2,pcall(p.env.GetPlayerMoney))
 p.log(string.format('UI_BUILD_PLOT slot=%d plot=%s how=%s component=%s placed=%s fullypaid=%s owned_space=%s affordable=%s price=%s money=%s',
  slot,tostring(plot),how,tostring(d.component),tostring(d.placed),tostring(d.fullypaid),tostring(d.isinownedspace),
  tostring(d.affordable),tostring(d.price),tostring(money)))
end
-- The station menu's reload of the plan after a commit (K.applied; the game of 7 Dec 2026: station building went wrong).
-- The stock menu reloads 0.1 s after its Confirm (menu.updatePlan: ShowConstructionMap(holomap, station, "", false), the
-- station's planned sequence into the construction map). The commit only makes the build task; the station's planned
-- sequence is the build processor's task, and X4's build storage script takes the new task over in its handler of
-- event_build_added (aiscripts/build.buildstorage.xml process_build), at its next turn in the simulation. In a session
-- the commit runs at its apply, in the probe's frame, and the reload made right there read the plan from before the
-- commit: a new station's menu went empty (the plan was "gone" and was put in again by hand), a standing station's
-- menu showed its old plan, while the confirmed plan was building on every client. Now the reload waits until the
-- station's planned sequence is no longer the base the plan was made against (gate.ui_build_planned; the apply's row
-- names the base), at most K.PLAN_SETTLE_LIMIT seconds. Display only: what reaches the game is unchanged. Both through
-- the replay core's shared menu wait (X4LAN_UI_MENUS U.wait): this client's own Confirm from the click (K.plan_wait: the
-- commit of this station lands, then the planned sequence is no longer the base read at the click), another player's
-- commit of the station this menu shows from its apply (K.plan_settle_begin, while this player has no changes).
K.PLAN_SETTLE_LIMIT=20
K.PLAN_LANDED_SETTLE=3   -- seconds after this client's own commit landed: the menu is drawn again even if the planned sequence kept its base
function K.now(p)
 local env=p and p.env
 if env and env.getElapsedTime then local ok,t=pcall(env.getElapsedTime);if ok and type(t)=='number' then return t end end
 return os.clock()
end
K.PLAN_WHAT='^SetConstructionSequenceFromConstructionMap task=(%d) plan=(%x+) base=(%x+) station=(%d+)'
-- The station of the batch's plan commit (its apply's row), or nil; the open station menu's station as decimal digits.
function K.plan_station(seen)
 local id,task,base
 for _,what in ipairs(seen) do
  local t,_,b,s=what:match(K.PLAN_WHAT)
  if t then id,task,base=s,t,b end
 end
 return id,task,base
end
function K.menu_station(p,station)
 return station and station.container and (tostring(p.env.ConvertIDTo64Bit(station.container)):gsub('ULL$','')) or nil
end
-- At the click of Confirm (K.AFTER): the shared wait for this commit (nil without the replay core's menus or a reader).
function K.plan_wait(S,menu)
 local p=S.p
 local U=p and p.replay and p.replay.menus
 local id=K.menu_station(p,menu)
 local planned=p and p.gate.ui_build_planned
 local base=id and planned and planned(id)
 if S.plan_waiting then S.plan_waiting.cancel();S.plan_waiting=nil end
 if not (U and U.wait and base) then return end
 -- the menu had unconfirmed changes at the click (the wrapper reads it before the stock Confirm; unknown: as changed)
 local changed=S.click_changes~=false
 local task,landed_at,why
 local w
 -- a plan in many parts (S.sending: the session's sent()) arrives part by part: the wait is kept that much longer
 local keep=K.PLAN_SETTLE_LIMIT+(S.sending and math.ceil(S.sending.parts/K.SEND_STEPS_PER_S) or 0)
 w=U.wait{name='station_plan',keep=keep,local_call=false,
  -- this station's commit ran (applied; or skipped, the same on every client: the menu shows what the station holds)
  landed=function(what)
   if not what:find('^SetConstructionSequenceFromConstructionMap') then return false end
   local t1,_,_,s=what:match(K.PLAN_WHAT)
   if t1 and s~=id then return false end
   task=t1 or 'skipped'
   why=not t1 and what:match('skipped=(%S+)') or nil
   landed_at=K.now(p)
   return true
  end,
  -- X4's build storage took the task over: the planned sequence is no longer the one the plan was made against; or
  -- K.PLAN_LANDED_SETTLE seconds after the landing anyway (a plan equal to the station's planned one never changes it:
  -- the owner's game of 19 Dec, player 2, nine Confirms in a row each waited the whole keep and the menu never redrew)
  after=function()
   if task~='1' or K.PLAN_SETTLE_OFF then return true end
   local fp=planned(id)
   if fp==nil or fp~=base then return true end
   return landed_at~=nil and K.now(p)-landed_at>=K.PLAN_LANDED_SETTLE
  end,
  redraw=function()
   if S.plan_waiting==w then S.plan_waiting=nil end
   local fp=planned(id)
   local taken=task=='1' and fp~=nil and fp~=base
   -- the stock reload (the station's planned sequence into the editor) only when it shows what the player confirmed:
   -- X4 took the plan, or the player had no changes. Else the editor keeps the player's changes and one line says why
   -- (the owner's game of 19 Dec 2026, player 2: the reload drew the station's old plan over his edits, 'reset the plan')
   if taken or not changed or K.PLAN_SETTLE_OFF then
    local m=K.shown_menu(p,'StationConfigurationMenu')
    if m and K.menu_station(p,m)==id then m.updatePlan=p.env.getElapsedTime and p.env.getElapsedTime() or 0 end
   else
    K.plan_kept(S,id,task,why)
   end
   -- X4 had not yet taken the plan over: drawn once more when it has (display only)
   if task=='1' and not taken and not K.PLAN_SETTLE_OFF then K.plan_late(p,U,id,base,planned) end
  end}
 S.plan_waiting=w
 return w
end
-- One line for an own Confirm whose plan is not the station's plan (K.plan_wait): by what its commit did on every client.
K.PLAN_SKIPPED={plan_changed='the station\'s plan changed before yours arrived',plot_changed='the plot changed before your plan arrived',
 plan_pending='a plan for this station was already accepted this tick',plan_limit='too many plans were accepted this tick',
 owner='the station is not your company\'s',gone='the station is gone',plan_off='station plans are not shared in this session',
 macro='a module of it is unknown to another player\'s game',connection='a module connection of it is unknown to another player\'s game'}
function K.plan_kept_text(task,why)
 if task=='1' then
  return 'Multiplayer: your station plan reached every player, but the station has not switched to it yet. Your changes stay in the editor.'
 elseif task=='0' then
  return 'Multiplayer: your station plan was not taken - X4 made no build task from it. Your changes stay in the editor.'
 elseif task=='skipped' then
  return 'Multiplayer: your station plan was not applied - '..(K.PLAN_SKIPPED[why or ''] or tostring(why or 'refused'))..'. Your changes stay in the editor.'
 end
 return 'Multiplayer: your station plan has not arrived yet. Your changes stay in the editor; press Confirm again if it does not.'
end
function K.plan_kept(S,id,task,why)
 local p=S.p
 p.log(string.format('UI_BUILD_PLAN_KEPT tick=%s station=%s task=%s why=%s',tostring(S.tick or '-'),tostring(id),tostring(task or '-'),tostring(why or '-')))
 if p.notify then pcall(p.notify,K.plan_kept_text(task,why)) end
end
-- The second drawing of K.plan_wait: the planned sequence leaves the commit's base later than K.PLAN_LANDED_SETTLE (only
-- then: at the end of its keep without that, the editor keeps what it shows).
function K.plan_late(p,U,id,base,planned)
 U.wait{name='station_plan_late',landed=false,keep=K.PLAN_SETTLE_LIMIT,local_call=false,
  after=function() local fp=planned(id);return fp==nil or fp~=base end,
  redraw=function()
   local fp=planned(id)
   if fp~=nil and fp==base then return end
   local m=K.shown_menu(p,'StationConfigurationMenu')
   if m and K.menu_station(p,m)==id then m.updatePlan=p.env.getElapsedTime and p.env.getElapsedTime() or 0 end
  end}
end
-- The measurement at every plan apply this menu sees: its station's planned sequence then, the plan the map shows.
function K.plan_row(S,p,station,slot,seen)
 local id,task,base=K.plan_station(seen)
 if not id or not p.gate.ui_build_planned then return end
 local fp,count=p.gate.ui_build_planned(id)
 local entries=type(station.constructionplan)=='table' and #station.constructionplan or -1
 p.log(string.format('UI_BUILD_PLAN_APPLIED tick=%s slot=%d station=%s task=%s base=%s planned=%s/%s map=%d shown=%s',tostring(S.tick),slot,id,task,base,
  tostring(fp),tostring(count),entries,tostring(K.menu_station(p,station)==id)))
end
-- The loadout page has its own haschanges flag. The player can also start editing
-- between the peer's commit and the build storage script taking the new plan.
function K.keep_draft(S,p,m,id,task,base,dropped)
 if not (m.haschanges or m.loadoutMode) then return false end
 if task=='0' then return true end
 local old=S.old_draft
 if task=='1' and not p.factions and p.gate.ui_build_planned and not (old and old.menu==m and old.station==id) then
  S.old_draft={menu=m,station=id,base=base}
 end
 if p.notify and not (dropped and dropped==id) then
  pcall(p.notify,'Multiplayer: another player changed the plan of this station. Cancel your module changes to see it.')
 end
 return true
end
-- Another player's commit of the station this menu shows (this player has no unconfirmed changes), from its apply: the
-- shared wait opened at the apply (landed=false: the commit has run), the planned sequence no longer the commit's base.
-- Without the replay core's menus, a cancel, a plan X4 refused (no task), another station or no reader: the reload at
-- once, as before.
function K.plan_settle_begin(S,p,station,slot,seen,now)
 local id,task,base=K.plan_station(seen)
 local U=p.replay and p.replay.menus
 local planned=p.gate.ui_build_planned
 if not task or task~='1' or not planned or not (U and U.wait) or id~=K.menu_station(p,station) or K.PLAN_SETTLE_OFF then station.updatePlan=now;return end
 U.wait{name='station_plan_other',landed=false,keep=K.PLAN_SETTLE_LIMIT,local_call=false,
  after=function() local fp=planned(id);return fp==nil or fp~=base end,
  redraw=function()
   local m=K.shown_menu(p,'StationConfigurationMenu')
   if m and K.menu_station(p,m)==id then
    if slot~=(p.own_slot or 1) and K.keep_draft(S,p,m,id,task,base) then return end
    m.updatePlan=p.env.getElapsedTime and p.env.getElapsedTime() or 0
   end
  end}
end
-- The open menus read a plot again (K.applied's plot_settle): the stock menus do it right after ExtendBuildPlot and
-- PayBuildPlotSize answer, when in a session the plot is still the old one: the box in the picture did not grow, the
-- size and the fee stayed, "Buy" seemed to do nothing (a person's report of run t2, 17 Nov), while the calls did land
-- on every client a few ticks later. Display only: the holomap's box, the menu's own plot record, a redraw.
function K.plot_settled(S,p,now)
 local station=K.shown_menu(p,'StationConfigurationMenu')
 if station and type(station.plotData)=='table' and station.plotData.component and station.holomap and station.holomap~=0 then
  p.C.UpdateConstructionMapBuildPlot(station.holomap)
  station.updatePlotData(station.plotData.component)
  K.station_refresh(S,station,now)
 end
 local map=K.shown_menu(p,'MapMenu')
 if map and map.infoTableMode=='plots' and type(map.plotData)=='table' and map.plotData.placed and map.plotData.component and map.holomap and map.holomap~=0 then
  p.C.UpdateMapBuildPlot(map.holomap)
  map.updatePlotData(map.plotData.component,true)
  map.refreshInfoFrame()
 end
end
-- A plot's size while this player's own is on its way. The stock menus send a slider's move as an addition to the size
-- they read last, and read it again as soon as the slider is let go: in a session that was the old size still, the slider
-- jumped back, and the growth drawn once more was added once more, past X4's 20 km an axis; from then on X4 threw the
-- menu away at every opening ("Start value is bigger than max select value", players' games, 29 Dec). The gate sends the
-- size to reach (plot_size.rs) and says here what the menus are to show: the stock record with that size and its price.
-- A plot that is too long already (a save of before) is shown cut to the limit, not below what the station's modules
-- need, those of the plan on the screen and those that stand; the next size this player draws puts it right everywhere.
function K.plot_shown(p,station,data)
 local env,C=p.env,p.C
 if type(data)~='table' or type(data.dimensions)~='table' then return end
 local id=tostring(env.ConvertStringTo64Bit(tostring(station))):gsub('ULL$','')
 local need,size,off=data.minimumdimensions or {},C.GetMinimumBuildPlotSize(station),C.GetMinimumBuildPlotCenterOffset(station)
 local least={}
 for i,side in ipairs({'posX','posY','posZ','negX','negY','negZ'}) do
  local axis=side:sub(4):lower()
  least[i]=math.max((need[side] or 0)*1000,size[axis]/2+(i<4 and off[axis] or -off[axis]))
 end
 local shown,px,py,pz,nx,ny,nz=p.gate.ui_build_plot(id,unpack(least))
 if shown~=1 and shown~=2 then return end
 local up,down=function(m) return math.ceil(m/1000) end,function(m) return math.floor(m/1000) end
 data.dimensions={posX=up(px),negX=down(nx),posY=up(py),negY=down(ny),posZ=up(pz),negZ=down(nz)}
 data.size={x=(px+nx)/1000,y=(py+ny)/1000,z=(pz+nz)/1000}
 local paid=tonumber(C.GetBuildPlotPayment(station,require('ffi').new('bool[1]',0))) or 0
 data.price=tonumber(C.GetBuildPlotPrice(data.sector,data.position,px+nx,py+ny,pz+nz,env.GetComponentData(env.ConvertStringTo64Bit(tostring(station)),'owner')))-paid
 data.affordable=env.GetPlayerMoney()>=data.price
 data.fullypaid=not data.isinownedspace or data.price<=0
 return shown
end
-- The stock reader of a plot (Helper.getPlotData, every menu's) with K.plot_shown behind it; looked at each frame: a UI
-- reload makes a new one, a mod may put its own there.
function K.plot_reader(S,p)
 local H=p.env.Helper
 if type(H)~='table' or type(H.getPlotData)~='function' or not p.gate.ui_build_plot then return end
 local mine=H.x4lan_plot_reader
 if mine and mine.session==S and mine.reads==H.getPlotData then return end
 local stock=mine and mine.reads==H.getPlotData and mine.stock or H.getPlotData
 mine={session=S,stock=stock}
 mine.reads=function(station,...)
  local data=stock(station,...)
  local ok,why=pcall(K.plot_shown,p,station,data)
  if not ok and not S.plot_shown_why then S.plot_shown_why=true;p.log('UI_BUILD_MENU_ERROR tick='..tostring(S.tick)..' plot_shown why='..tostring(why)) end
  return data
 end
 H.x4lan_plot_reader,H.getPlotData=mine,mine.reads
end
-- A plot that was fully paid and is not any more after another player's resize (owner's game, 13 Dec 2026: "station
-- plots are getting unbought sometimes": a player enlarged a plot the other had bought; X4 leaves the added part of a
-- plot in a faction's space unpaid until "Buy", its rule for one player too, the earlier payment kept). Every client
-- reads the player's plots with the stock menu's own test (Helper.getPlotData: the paid size covers the size, and the
-- payment the price when the station moved) at the same tick once the plot calls have stopped; a plot that went from
-- fully paid to not gets one row on every client and one chat line on the clients of the players who did not resize
-- it (they see it in their own menu). Read only, display only: nothing here reaches the game. Coop only.
K.PLOT_PAID_TICKS=15
K.PLOT_PAID_CDEFS={'typedef struct { float x; float y; float z; } Coord3D;',
 'typedef struct { float x; float y; float z; float yaw; float pitch; float roll; } UIPosRot;',
 'Coord3D GetBuildPlotSize(UniverseID stationid);','Coord3D GetPaidBuildPlotSize(UniverseID stationid);',
 'Coord3D GetBuildPlotCenterOffset(UniverseID stationid);','UniverseID GetSectorControlStation(UniverseID sectorid);',
 'int64_t GetBuildPlotPayment(UniverseID stationid, bool* positionchanged);','UIPosRot GetObjectPositionInSector(UniverseID objectid);',
 'int64_t GetBuildPlotPrice(UniverseID sectorid, UIPosRot location, float x, float y, float z, const char* factionid);'}
-- One plot: fully paid (true/false), the part not paid (credits), its name; nil when it is no plot in a faction's space.
function K.plot_paid_of(p,station)
 local env,C=p.env,p.C
 local id=env.ConvertStringTo64Bit(tostring(station))
 local sector,name=env.GetComponentData(id,'sectorid','name')
 if not sector then return nil end
 local owner=env.GetComponentData(sector,'owner')
 if owner=='ownerless' or owner=='xenon' then return nil end    -- the stock test: space nobody owns is always paid
 local size,paid=C.GetBuildPlotSize(id),C.GetPaidBuildPlotSize(id)
 local moved=require('ffi').new('bool[1]',0)
 local payment=tonumber(C.GetBuildPlotPayment(id,moved)) or 0
 if payment<=0 and paid.x<=0 and paid.y<=0 and paid.z<=0 then return nil end   -- never bought: no paid part to lose
 local full=tonumber(C.GetBuildPlotPrice(env.ConvertIDTo64Bit(sector),C.GetObjectPositionInSector(id),size.x,size.y,size.z,'player')) or 0
 local fully=paid.x>=size.x and paid.y>=size.y and paid.z>=size.z and ((not moved[0]) or payment>=full)
 return fully,math.max(0,full-payment),tostring(name or '')
end
-- Every plot of the player's: {decimal id = {fully, missing, name}}.
function K.plot_paid_scan(p)
 for _,line in ipairs(K.PLOT_PAID_CDEFS) do pcall(require('ffi').cdef,line) end
 local out={}
 if type(p.env.GetContainedStationsByOwner)~='function' then return out end
 for _,station in ipairs(p.env.GetContainedStationsByOwner('player',nil,true) or {}) do
  local key=tostring(p.env.ConvertIDTo64Bit(station)):gsub('ULL$','')
  local ok,fully,missing,name=pcall(K.plot_paid_of,p,station)
  if ok and fully~=nil then out[key]={fully=fully,missing=missing,name=name} end
 end
 return out
end
-- The check at the tick after a burst of plot calls: rows and lines for the plots that went from fully paid to not.
function K.plot_paid_check(S,p,tick)
 local now=K.plot_paid_scan(p)
 local before,resizer=S.plot_paid,S.plot_resizer
 S.plot_paid,S.plot_resizer=now,nil
 if not before or not resizer then return 0 end
 local keys={}
 for key in pairs(now) do keys[#keys+1]=key end
 table.sort(keys)
 local lines=0
 for _,key in ipairs(keys) do
  local was,is=before[key],now[key]
  if was and was.fully and not is.fully then
   lines=lines+1
   local credits=string.format('%.0f',is.missing)   -- credits (the save keeps cents)
   p.log(string.format('UI_BUILD_PLOT_UNPAID tick=%d slot=%d station=%s missing=%s',tick,resizer,key,credits))
   if resizer~=(p.own_slot or 1) then
    local chat=p.env.X4LAN_CHAT or rawget(_G,'X4LAN_CHAT')
    local who=chat and chat.section and chat.section.name_of and (chat.section.shown or chat.section.name_of)(resizer) or ('Player '..resizer)
    if chat and chat.notice then
     pcall(chat.notice,string.format('%s enlarged the plot of %s: %s Cr of it is not bought yet.',who,is.name,credits))
    end
   end
  end
 end
 return lines
end
-- Every layout that exists checked: true and the missing type names, or nil and the first difference.
function K.check_layouts(ffi_)
 local missing={}
 for _,entry in ipairs(K.LAYOUTS) do
  local name,size,fields=entry[1],entry[2],entry[3]
  if pcall(ffi_.typeof,name) then
   if ffi_.sizeof(name)~=size then return nil,name..' size '..tostring(ffi_.sizeof(name)) end
   for field,offset in pairs(fields) do
    local ok,at=pcall(ffi_.offsetof,name,field)
    if not ok or at~=offset then return nil,name..'.'..field..' '..tostring(at) end
   end
  else missing[#missing+1]=name end
 end
 table.sort(missing)
 return true,missing
end
-- The families of a replay mask: build, assets (either may be off).
function K.parts(mask)
 local function has(bit) return math.floor(mask/bit)%2==1 end
 return has(K.FAMILY.build),has(K.FAMILY.assets)
end

-- Whether a replay mask holds every family of a list (by name).
function K.has_all(mask,names)
 for _,name in ipairs(names or {}) do
  local bit=K.ORDER_FAMILY[name] or K.FAMILY[name]
  if not bit or math.floor(mask/bit)%2~=1 then return false,name end
 end
 return true
end

-- SellPlayerShip returns void. Reserve the actual hull for this replay tick only,
-- then consult the world again. These are resolved local IDs, never wire IDs.
local function sold(S,tick,key)
 return S.sale_tick==tick and S.sold[key]
end
local function note_sale(S,tick,bytes)
 local ffi=require('ffi')
 local id=ffi.new('uint64_t[1]')
 ffi.copy(id,bytes,8)
 if S.sale_tick~=tick then S.sale_tick=tick;S.sold={} end
 S.sold[tostring(id[0]):gsub('ULL$','')]=true
end

-- The two stock Buy licence buttons send a transfer and PayBuildPlotSize.
-- Recheck the shared plot, its exact geometry and creditor before either act.
-- The previous payment may not be visible until the next simulated step.
local function licence_review(S,p,tick,args,target)
 if p.factions or type(target)~='string' or #target~=32 then return 'plot_changed' end
 local env,C,ffi=p.env,p.C,require('ffi')
 local station=ffi.new('uint64_t[1]')
 local box=ffi.new('float[6]')
 ffi.copy(station,target,8)
 ffi.copy(box,target:sub(9),24)
 local id=station[0]
 if id==0 then return 'plot_changed' end
 local key=tostring(id):gsub('ULL$','')
 if S.licence_tick==tick and S.licences[key] then return 'plot_paid' end
 -- The UI uses component handles, whereas the C calls below take UniverseID.
 local owned,sector=env.GetComponentData(env.ConvertStringToLuaID(key),'isplayerowned','sectorid')
 if not owned or not sector then return 'plot_changed' end
 local owner=env.GetComponentData(sector,'owner')
 if not owner or owner=='ownerless' or owner=='xenon' then return 'plot_changed' end
 local sectorid=env.ConvertIDTo64Bit(sector)
 local control=C.GetSectorControlStation(sectorid)
 local recipient=args[2]
 if type(recipient)=='userdata' then recipient=env.ConvertIDTo64Bit(recipient) end
 if not control or control==0 or tostring(recipient):gsub('ULL$','')~=tostring(control):gsub('ULL$','') then
  return 'plot_changed'
 end
 local size,offset=C.GetBuildPlotSize(id),C.GetBuildPlotCenterOffset(id)
 if size.x~=box[0] or size.y~=box[1] or size.z~=box[2] or
    offset.x~=box[3] or offset.y~=box[4] or offset.z~=box[5] then return 'plot_changed' end
 local paid=C.GetPaidBuildPlotSize(id)
 local moved=ffi.new('bool[1]',0)
 local payment=tonumber(C.GetBuildPlotPayment(id,moved))
 local cost=tonumber(C.GetBuildPlotPrice(sectorid,C.GetObjectPositionInSector(id),size.x,size.y,size.z,'player'))
 if not payment or not cost or payment<0 or cost<0 then return 'plot_changed' end
 if paid.x>=size.x and paid.y>=size.y and paid.z>=size.z and (not moved[0] or payment>=cost) then
  return 'plot_paid'
 end
 local price,balance=tonumber(args[1]),tonumber(env.GetPlayerMoney())
 if not price or price~=math.max(0,cost-payment) then return 'plot_changed' end
 if not (balance and price<=balance) then return 'plot_funds' end
 return nil,key
end

-- An editor's slider sets a final balance. The map's separate transfer
-- control sends a relative amount, so only tag these two confirmations.
local BUDGET='budget1'
local function budget_scope(name)
 return name=='StationConfigurationMenu.buttonConfirmMoney' or
        name=='StationConfigurationMenu.buttonSetMoneyToEstimate'
end
local function budget_cents(amount)
 assert(type(amount)=='number' and amount>=0 and amount*100<2^53)
 return math.floor(amount*100+0.5)
end
local function storage_money(env,component)
 local key=assert(X4LAN_UI_TRADE.id_text(env,component))
 local balance,owned=env.GetComponentData(env.ConvertStringToLuaID(key),'money','isplayerowned')
 assert(owned)
 return budget_cents(tonumber(balance))
end
local function budget_text(cents)
 return string.format(cents%100==0 and '%.0f' or '%.2f',cents/100)
end

-- X4 sums the equipment, trade-ins and repairs when the ship editor displays
-- the cart. Keep the actual split with this upgrade plan, before it is moved
-- into the shopping list. Neither the aggregate debit nor AddBuildTask6 alone
-- carries the old hull price. No menu recalculation or second payment.
local MIXED='refit1'
local function watch_refit(S,p,m)
 local original=m.checkEquipment
 if type(original)~='function' then return end
 local quotes=setmetatable({},{__mode='k'})
 local function remember(result,removed,_,added,repairs)
  local plan=m.upgradeplan
  if type(plan)~='table' or not m.object or m.object==0 then return end
  quotes[plan]=nil
  if m.mode~='upgrade' or m.isplayerowned or m.objectgroup or not result[3] or not result[4] or
     #repairs~=1 or repairs[1].component~=tostring(m.object) or m.repairdiscounts.totalfactor~=1 then return end
  local hull=tonumber(repairs[1].price)
  if not hull or hull<=0 or hull%1~=0 then return end
  local parts,staff=0,0
  local function sum(groups,sign)
   for _,rows in pairs(groups) do
    for _,row in ipairs(rows) do
     local value=sign*row.amount*row.price
     if row.ware==m.crew.ware then staff=staff+value else parts=parts+value end
    end
   end
  end
  sum(removed,-1)
  sum(added,1)
  local round=p.env.RoundTotalTradePrice
  local equipment=round(parts)+round(staff)
  if equipment<=0 or round(parts+hull)~=result[1] or round(staff)~=result[2] or
     hull+equipment~=result[1]+result[2] then return end
  quotes[plan]={yard=m.container,ship=m.object,hull=hull,equipment=equipment}
 end
 m.checkEquipment=function(...)
  local result=pack(original(...))
  if not S.applying then pcall(remember,result,...) end
  return unpack(result,1,result.n)
 end
 S.refit_quote=function(total)
  local list=m.shoppinglist
  local row=list and #list==1 and list[1]
  local q=row and quotes[row.upgradeplan]
  if q and row.hasupgrades and not row.objectgroup and row.amount==1 and q.ship==row.object and
     q.yard==m.container and row.price+row.crewprice==total and q.hull+q.equipment==total then return q end
 end
end

-- Repairing a docked hull uses a payment followed by a station signal. Both
-- records belong to one purchase. Check X4's current quote for the whole
-- hull, not the quote another pilot might already have paid on this tick.
local function repair_review(S,p,tick,slot,args,signal,task)
 local env,C=p.env,p.C
 local function decimal(id)
  if type(id)=='userdata' then id=env.ConvertIDTo64Bit(id) end
  local key=tostring(id):gsub('ULL$','')
  if not key:match('^[1-9]%d*$') then error('invalid repair reference') end
  return key
 end
 if signal[2]~=K.REPAIR_SIGNAL or (args and decimal(args[2])~=decimal(signal[1])) then return 'repair_changed' end
 local key=decimal(signal[3])
 if sold(S,tick,key) then return 'repair_changed' end
 if S.repair_tick~=tick then S.repair_tick=tick;S.repaired={} end
 if S.repaired[key] then return 'repair_pending' end
 local ship=env.ConvertStringToLuaID(key)
 local owned,docked,hp=env.GetComponentData(ship,'isplayerowned','isdocked','hullpercent')
 if not owned or not docked or K.other_ship(p,ship,slot) then return 'repair_changed' end
 if not args then return nil,key end -- a free repair has no preceding debit
 local price,balance=tonumber(args[1]),tonumber(env.GetPlayerMoney())
 if not price or not balance or not (price>=0) then return 'repair_changed' end
 local plan=signal[4]
 if type(plan)=='table' and plan[1]==100 and type(plan[2])=='table' and next(plan[2])==nil then
  if not tonumber(hp) or tonumber(hp)>=100 then return 'repair_done' end
  pcall(require('ffi').cdef,'int64_t GetRepairPrice(UniverseID componenttorepairid, UniverseID containerid);')
  local current=C.GetRepairPrice(env.ConvertStringTo64Bit(key),env.ConvertStringTo64Bit(decimal(signal[1])))
  if args[3]==MIXED then
   local hull,equipment=args[4],args[5]
   if type(hull)~='number' or type(equipment)~='number' or hull<=0 or equipment<=0 or price>=2^53 or
      hull%1~=0 or equipment%1~=0 or hull+equipment~=price or tonumber(current)~=hull or
      type(task)~='string' or #task~=24 then return 'repair_changed' end
   local ffi=require('ffi')
   local fields=ffi.new('uint64_t[3]')
   ffi.copy(fields,task,24)
   if decimal(fields[0])~=decimal(signal[1]) or decimal(fields[1])~=key or tonumber(fields[2])~=price then
    return 'repair_changed'
   end
  elseif tonumber(current)~=price then return 'repair_changed' end
 elseif args[3]==MIXED then return 'repair_changed' end
 if price>balance then return 'insufficient_funds' end
 return nil,key
end

-- At apply, before paying for any hull, the probe is in the shared world.
-- A passenger can walk onto a different ship while the seller's map is open.
-- Use the actual player entity of each walking slot, not its last ship, the
-- local presentation's GetPlayerID or the stand-in figure on the bridge.
local function passenger_ships(p,seller)
 if not p.slots or seller<1 or seller>p.slots then return nil end
 local ships={}
 for k=1,p.slots do
  if k~=seller then
   local walking=p.gate.pilot_foot_walking(k)
   if walking==1 then
    local player=p.gate.ui_inventory_player(k)
    if not player or not player:match('^[1-9]%d*$') then return nil end
    local room=p.C.GetContextByClass(p.env.ConvertStringTo64Bit(player),'room',false)
    if not room or room==0 then return nil end
    local ship=p.C.GetContextByClass(room,'ship',false)
    if not ship then return nil end
    if ship~=0 then ships[X4LAN_UI_TRADE.id_text(p.env,ship)]=true end
   elseif walking~=0 then return nil end
  end
 end
 return ships
end

-- Refits put an Equip order on an existing ship. Two open configuration
-- screens can still display the same hull. Check its current orders before
-- taking the money and remember purchases until X4 exposes the order.
-- A shared sale must check the same orders before its credit. The gate
-- passes only the decoded hulls of this one payment, without new builds.
local function refit_review(S,p,tick,targets,sale,seller)
 if type(targets)~='string' or #targets==0 or #targets%8~=0 then return 'refit_unavailable' end
 local ffi=require('ffi')
 local id=ffi.new('uint64_t[1]')
 local picked={}
 local yard,total,aboard=nil,0,nil
 if sale then
  local station=sale[2]
  if type(station)=='number' and not (station>0 and station<2^53 and station%1==0) then return 'sale_price' end
  local key=X4LAN_UI_TRADE.id_text(p.env,station)
  if not key or not key:match('^[1-9]%d*$') then return 'sale_price' end
  yard=p.env.ConvertStringTo64Bit(key)
  if not yard or yard==0 then return 'sale_price' end
  local known,ships=pcall(passenger_ships,p,seller)
  if not known or not ships then return 'sale_location' end
  aboard=ships
 end
 if S.equip_tick~=tick then S.equip_tick=tick;S.equip_charged={} end
 for i=1,#targets,8 do
  local key=targets:sub(i,i+7)
  if picked[key] or S.equip_charged[key] then return 'refit_pending' end
  ffi.copy(id,key,8)
  if id[0]==0 then return 'refit_unavailable' end
  local decimal=tostring(id[0]):gsub('ULL$','')
  if aboard and aboard[decimal] then return 'sale_passenger' end
  if sold(S,tick,decimal) then return 'refit_unavailable' end
  local ship=p.env.ConvertStringToLuaID(decimal)
  if not p.env.GetComponentData(ship,'isplayerowned') then return 'refit_unavailable' end
  local n=tonumber(p.C.GetNumOrders(id[0]))
  if not n or n<0 or n>65535 then return 'refit_unavailable' end
  if n>0 then
   local list=ffi.new('Order3[?]',n)
   if tonumber(p.C.GetOrders3(list,n,id[0]))~=n then return 'refit_unavailable' end
   for j=0,n-1 do
    if list[j].orderdef==nil then return 'refit_unavailable' end
    if ffi.string(list[j].orderdef)=='Equip' then return 'refit_pending' end
   end
  end
  -- The map may still show a price from before the other pilot changed the cargo.
  -- Sum the current values in the menu's order, with the same yard and no rounding.
  if sale then
   local ok,value=pcall(p.env.GetTotalValue,p.env.ConvertStringTo64Bit(decimal),true,yard)
   if not ok or type(value)~='number' or not (value>0 and value<math.huge) then return 'sale_price' end
   total=total+value
  end
  picked[key]=true
 end
 if sale and total~=sale[1] then return 'sale_price' end
 return nil,picked
end

-- The stock menu can answer "ok" for a request it actually ignores. Read the
-- same lists the menu uses (including incoming transfers) at replay time.
-- IDs and NPC seeds never pass through a Lua number. A reservation lasts for
-- one tick only, in case the next pilot arrives before X4 updates its list.
local function start_crew_review(S,tick)
 local ffi=require('ffi')
 if not S.crew_api then
  for _,decl in ipairs({
   'uint32_t GetNumPeopleAfterOrders(UniverseID controllableid, int32_t numorders);',
   'uint32_t GetPeopleAfterOrders(NPCInfo* result, uint32_t resultlen, UniverseID controllableid, int32_t numorders);',
   'uint32_t GetPeopleCapacity(UniverseID controllableid, const char* macroname, bool includepilot);',
   'bool HasPersonArrived(UniverseID,NPCSeed);',
   'bool IsPersonTransferScheduled(UniverseID,NPCSeed);',
   'UniverseID GetInstantiatedPerson(NPCSeed,UniverseID);'
  }) do pcall(ffi.cdef,decl) end
  S.crew_api=true
 end
 if S.crew_tick~=tick then
  S.crew_tick=tick;S.crew_places={};S.captain_posts={};S.assigned_actors={}
 end
 return ffi
end

local function crew_roster(C,ffi,temp,key)
 ffi.copy(temp,key,8)
 local id=temp[0]
 local n=tonumber(C.GetNumPeopleAfterOrders(id,0))
 local cap=tonumber(C.GetPeopleCapacity(id,'',false))
 if n>65535 or cap>65535 or n>cap then return nil end
 local items={}
 if n>0 then
  local list=ffi.new('NPCInfo[?]',n)
  if tonumber(C.GetPeopleAfterOrders(list,n,id,0))~=n then return nil end
  for i=0,n-1 do
   temp[0]=list[i].seed
   local seed=tostring(temp[0])
   if items[seed] then return nil end
   items[seed]=true
  end
 end
 return {count=n,cap=cap,items=items}
end

-- A map may have named an instantiated actor, or a member of the ship's crew.
-- Keep the source list shared with ordinary exchanges. A successful move can be
-- visible immediately or after this tick, depending on the ship and the order.
local function captain_review(S,p,tick,entity,source,person,target)
 if #entity~=8 or #source~=8 or #person~=8 or #target~=8 then return -3 end
 local ffi=start_crew_review(S,tick)
 local temp=ffi.new('uint64_t[1]')
 local function id(bytes) ffi.copy(temp,bytes,8);return temp[0] end
 local actor,ship,seed,dest=id(entity),id(source),id(person),id(target)
 if dest==0 then return -3 end
 local planned,key
 if actor==0 then
  if ship==0 or seed==0 then return -3 end
  local list=crew_roster(p.C,ffi,temp,source)
  if not list then return -3 end
  key=tostring(seed)
  planned=S.crew_places[source] or list
  if not list.items[key] or not planned.items[key] or not p.C.HasPersonArrived(ship,seed)
    or p.C.IsPersonTransferScheduled(ship,seed) then return -1 end
  actor=p.C.GetInstantiatedPerson(seed,ship)
 elseif ship~=0 or seed~=0 then return -3 end
 if actor~=0 and S.assigned_actors[tostring(actor)] then return -1 end
 if S.captain_posts[target] then return -2 end
 -- An on-board promotion may deliberately replace the current pilot. A
 -- transfer from another ship needs the advertised post to still be vacant.
 if ship~=0 and ship~=dest then
  local obj=p.env.ConvertStringToLuaID((tostring(dest):gsub('ULL$','')))
  local pilot=p.env.GetComponentData(obj,'assignedpilot')
  if pilot and tostring(pilot)~='0' then return -2 end
 end
 return 1,function()
  S.captain_posts[target]=true
  if actor~=0 then S.assigned_actors[tostring(actor)]=true end
  if planned then
   planned.items[key]=nil;planned.count=planned.count-1
   S.crew_places[source]=planned
  end
 end
end

local function crew_review(S,C,tick,left,right,out1,out2)
 local ffi=start_crew_review(S,tick)
 if #left~=8 or #right~=8 or left==right or #out1%8~=0 or #out2%8~=0 then return -3 end
 local temp=ffi.new('uint64_t[1]')
 -- X4's ffi.string requires a char pointer even with an explicit length.
 -- Use the same exact uint64_t text as the menu's roster, on both sides.
 local function selected(bytes)
  local seeds={}
  for i=1,#bytes,8 do
   ffi.copy(temp,bytes:sub(i,i+7),8)
   seeds[#seeds+1]=tostring(temp[0])
  end
  return seeds
 end
 out1,out2=selected(out1),selected(out2)
 local a,b=crew_roster(C,ffi,temp,left),crew_roster(C,ffi,temp,right)
 if not a or not b then return -3 end
 local pa,pb=S.crew_places[left] or a,S.crew_places[right] or b
 local moved={}
 local function available(seeds,from,to,planned,other)
  for _,seed in ipairs(seeds) do
   if moved[seed] or not from.items[seed] or to.items[seed] or not planned.items[seed] or other.items[seed] then
    return false
   end
   moved[seed]=true
  end
  return true
 end
 if not available(out1,a,b,pa,pb) or not available(out2,b,a,pb,pa) then return -1 end
 local delta=#out2-#out1
 if math.max(a.count,pa.count)+delta>a.cap or math.max(b.count,pb.count)-delta>b.cap then return -2 end
 -- Commit only after the actual call ran, never after a skipped or rejected call.
 return 1,function()
  local function take(seeds,from,to)
   for _,seed in ipairs(seeds) do
    from.items[seed]=nil;to.items[seed]=true
   end
  end
  take(out1,pa,pb);take(out2,pb,pa)
  pa.count=pa.count+delta;pb.count=pb.count-delta
  S.crew_places[left]=pa;S.crew_places[right]=pb
 end
end

-- In a shared company both clients can see the same ownerless ship and X4
-- will send both marines. Follow the single new pod produced inside the
-- synchronous ClaimShip call. Never guess which of several pods belongs to
-- the order. The fallback covers the current tick only. No per-frame scan.
local function claim_pods(p)
 local found={}
 for _,object in ipairs(assert(p.env.GetContainedObjectsByOwner('player'))) do
  local id=p.env.ConvertIDTo64Bit(object)
  if p.C.IsComponentClass(id,'ship_xs') then
   local macro=p.env.GetComponentData(object,'macro')
   if type(macro)=='string' and macro:find('_boardingpod_',1,true) then found[tostring(id)]=id end
  end
 end
 return found
end
local function claim_review(S,p,tick,source,target)
 if #source~=8 or #target~=8 or source==target then return -3 end
 local ffi=require('ffi')
 local temp=ffi.new('uint64_t[1]')
 local function object(bytes)
  ffi.copy(temp,bytes,8)
  if temp[0]==0 then error('missing claim reference') end
  return p.env.ConvertStringToLuaID((tostring(temp[0]):gsub('ULL$','')))
 end
 local pending=S.claims or {}
 S.claims=pending
 for key,order in pairs(pending) do
  if order.tick~=tick and not (order.pod and p.C.IsComponentOperational(order.pod)) then pending[key]=nil end
 end
 if pending[target] then return -1 end
 if not p.env.GetComponentData(object(target),'canbeclaimed') then return -2 end
 local marines,docked=p.env.GetComponentData(object(source),'hasavailablemarines','isdocked')
 if not marines or docked then return -2 end
 local ok,before=pcall(claim_pods,p)
 return 1,function()
  local order={tick=tick}
  pending[target]=order
  if ok then
   local valid,after=pcall(claim_pods,p)
   if valid then
    for key,pod in pairs(after) do
     if not before[key] then
      if order.pod then order.pod=nil;break end
      order.pod=pod
     end
    end
   end
  end
  return order.pod~=nil
 end
end

-- Local capture only. The map quotes the rows that have no errors. Bind the credit to exactly those
-- hulls and their yard before a hook can refuse one or split the selection. These runtime IDs never
-- enter the network payload. The gate sends the usual portable references in its native records.
local function sale_selection(S,env,price,yard)
 local ffi=require('ffi')
 local function id(value)
  if type(value)=='userdata' then value=env.ConvertIDTo64Bit(value) end
  if type(value)=='string' then value=env.ConvertStringTo64Bit((value:gsub('ULL$',''))) end
  -- X4 can also supply Lua numbers. Reject any ID that may already have lost precision.
  if type(value)=='number' then
   assert(value>0 and value<2^53 and value==math.floor(value),'unsafe numeric sale ID')
   return ffi.new('uint64_t',value)
  end
  assert(type(value)=='cdata' and value~=0,'expected a component ID, got '..type(value))
  return value
 end
 local station=id(yard)
 local list={station}
 if S.scope=='script.sell' then
  list[2]=id(S.sale_ship)
 else
  local quote=S.sale_menu and S.sale_menu.contextMenuData
  assert(S.scope=='MapMenu.buttonSellShips' and quote and quote.totalprice==price and id(quote.shipyard)==list[1])
  for _,row in ipairs(quote.ships) do
   if #row[2]==0 then list[#list+1]=id(row[1]) end
  end
 end
 assert(#list>=2 and #list<=255)
 -- X4 rejects a uint64_t array in ffi.string even with an explicit size.
 -- Keep all eight bytes, including embedded zeroes, in the local gate's byte order.
 for i,v in ipairs(list) do
  -- A reused uint64_t slot can yield stale bytes through the uint8_t alias in a LuaJIT trace.
  local word=ffi.new('uint64_t[1]',v)
  local b=ffi.cast('const uint8_t*',word)
  list[i]=string.char(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7])
 end
 return table.concat(list),station
end

-- The workbench draws an offer before the click. A second pilot may install a
-- different mod, or reroll the same recipe while the first menu is still open.
-- Never compare pointers, labels, padding, or a rounded display percentage.
local function mod_words(ffi,words)
 local b,bytes=ffi.cast('const uint8_t*',words),{}
 for i=0,ffi.sizeof(words)-1 do bytes[i+1]=string.char(b[i]) end
 return table.concat(bytes)
end
local function mod_state(p,ship)
 local ffi=require('ffi')
 local mod=ffi.new('UIShipMod2')
 if not p.C.GetInstalledShipMod2(ship,mod) then return '',nil end
 -- Quality, all four integer capacities and seven exact floating point stats.
 local words=ffi.new('uint32_t[12]',mod.Quality,mod.AddedUnitCapacity,mod.AddedMissileCapacity,
  mod.AddedCountermeasureCapacity,mod.AddedDeployableCapacity)
 local f=ffi.cast('float*',words)
 f[5],f[6],f[7],f[8]=mod.MassFactor,mod.DragFactor,mod.MaxHullFactor,mod.RadarRangeFactor
 f[9],f[10],f[11]=mod.RadarCloakFactor,mod.RegionDamageProtection,mod.HideCargoChance
 return mod_words(ffi,words),ffi.string(mod.Ware)
end
local function weapon_state(p,component)
 local ffi=require('ffi')
 local mod=ffi.new('UIWeaponMod')
 if not p.C.GetInstalledWeaponMod(component,mod) then return '',nil end
 local words=ffi.new('uint32_t[13]',mod.Quality,mod.AddedAmount)
 local f=ffi.cast('float*',words)
 f[2],f[3],f[4],f[5]=mod.DamageFactor,mod.CoolingFactor,mod.ReloadFactor,mod.SpeedFactor
 f[6],f[7],f[8],f[9]=mod.LifeTimeFactor,mod.MiningFactor,mod.StickTimeFactor,mod.ChargeTimeFactor
 f[10],f[11],f[12]=mod.BeamLengthFactor,mod.RotationSpeedFactor,mod.SurfaceElementFactor
 return mod_words(ffi,words),ffi.string(mod.Ware)
end
local function shield_state(p,ship)
 local ffi=require('ffi')
 local mod=ffi.new('UIShieldMod')
 if not p.C.GetInstalledShieldMod(ship,ship,'',mod) then return '',nil end
 local words=ffi.new('uint32_t[4]',mod.Quality)
 local f=ffi.cast('float*',words)
 f[1],f[2],f[3]=mod.CapacityFactor,mod.RechargeDelayFactor,mod.RechargeRateFactor
 return mod_words(ffi,words),ffi.string(mod.Ware)
end
local function mod_id(env,id)
 if type(id)=='number' then assert(id>0 and id<2^53 and id%1==0) end
 local text=assert(X4LAN_UI_TRADE.id_text(env,id))
 assert(text~='0' and text:match('^%d+$'))
 return text,env.ConvertStringToLuaID(text)
end
local function watch_mod(S,p,m)
 local prepare=m.prepareModWares
 if type(prepare)~='function' then return end
 local ffi=require('ffi')
 for _,proto in ipairs({'bool GetInstalledShipMod2(UniverseID,UIShipMod2*);',
    'size_t GetNumUpgradeSlots(UniverseID,const char*,const char*);',
    'UniverseID GetUpgradeSlotCurrentComponent(UniverseID,const char*,size_t);',
    'bool GetInstalledShieldMod(UniverseID,UniverseID,const char*,UIShieldMod*);',
    'bool CheckGroupedShieldModCompatibility(UniverseID,UniverseID,const char*,const char*);',
    'bool GetInstalledWeaponMod(UniverseID,UIWeaponMod*);','bool CheckWeaponModCompatibility(UniverseID,const char*);',
    'bool CanContainerEquipShip(UniverseID,UniverseID);','UniverseID GetTopLevelContainer(UniverseID);',
    'bool IsComponentOperational(UniverseID);'}) do pcall(ffi.cdef,proto) end
 -- Only a standalone dismantle uses this callback. The native dismantle
 -- inside buttonInstallMod already belongs to that installation's offer.
 local remove=m.buttonDismantleMod
 if type(remove)=='function' then
  m.buttonDismantleMod=function(kind,...)
   if kind~='weapon' and kind~='shield' then return remove(kind,...) end
   return S.with_scope('ShipConfigurationMenu.buttonDismantleMod',remove,kind,...)
  end
 end
 local function mount(v,index,component)
  local key,id=mod_id(p.env,component)
  local state,ware=weapon_state(p,p.env.ConvertIDTo64Bit(id))
  v.weapons[index]={key=key,id=id,state=state,ware=ware,at=assert(S.tick)}
 end
 local function mounts(v,s)
  for i=1,tonumber(p.C.GetNumUpgradeSlots(s,'','weapon')) do
   local c=p.C.GetUpgradeSlotCurrentComponent(s,'weapon',i)
   if c~=0 then mount(v,i,c) end
  end
 end
 local function visible()
  local ship,id=mod_id(p.env,m.object)
  local yard,station=mod_id(p.env,m.container)
  local s=p.env.ConvertIDTo64Bit(id)
  local state,ware=mod_state(p,s)
  local v={ship=ship,id=id,yard=yard,station=station,state=state,ware=ware,at=assert(S.tick),weapons={}}
  -- The ship selector prepares wares before rebuilding its slot list.
  -- An unavailable weapon query must never block an unrelated chassis edit.
  pcall(mounts,v,s)
  return v
 end
 m.prepareModWares=function(...)
  local result=pack(prepare(...))
  S.mod_visible=nil
  if m.mode=='modify' then
   local ok,row=pcall(visible)
   if ok then S.mod_visible=row end
  end
  return unpack(result,1,result.n)
 end
 local function main_shield(v,row)
  assert(row.group=='' and v.ship==mod_id(p.env,row.context) and v.ship==mod_id(p.env,m.object))
  local state,ware=shield_state(p,p.env.ConvertIDTo64Bit(v.id))
  v.shield={id=v.id,state=state,ware=ware,at=assert(S.tick)}
 end
 -- Redrawing a slot reads its installed roll again, even if the
 -- inventory did not change. Never refresh a stale view at click time.
 local display=m.displayModSlot
 if type(display)=='function' then
  m.displayModSlot=function(ft,kind,class,index,row,...)
   local v=S.mod_visible
   if kind=='weapon' and v and index then
    v.weapons[index]=nil
    if row then pcall(mount,v,index,row.component) end
   elseif kind=='shield' and v and index==1 then
    v.shield=nil
    if row then pcall(main_shield,v,row) end
   end
   return display(ft,kind,class,index,row,...)
  end
 end
end
local function mod_offer(S,p,m,remove,kind,component,ware,price,context,group,dismantle)
 local v=assert(S.mod_visible)
 local env=p.env
 assert(m.mode=='modify' and not m.isReadOnly)
 assert(v.ship==mod_id(env,m.object) and v.yard==mod_id(env,m.container))
 local entry=not remove and assert(m.modwaresByWare[ware])
 local key=mod_id(env,component)
 local view,index=v,nil
 if kind=='shield' then
  -- Dismantle takes the context and group in place of the recipe and price.
  if remove then context,group,ware,price=ware,price,nil,nil end
  assert(key==v.ship and mod_id(env,context)==key and group=='')
  local row=m.shieldgroups[1]
  assert(row.group=='' and mod_id(env,row.context)==key)
  view,index=assert(v.shield),group
 elseif kind=='weapon' then
  for i,row in pairs(v.weapons) do
   if row.key==key then assert(not index);view,index=row,i end
  end
  assert(index and not context and not group and key==mod_id(env,m.slots.weapon[index].component))
 else assert(kind=='ship' and key==v.ship) end
 if index then
  if remove then
   assert(not ware and not price and not dismantle and view.ware and view.ware~='')
   -- Nine arguments distinguish this from a truncated installation.
   local args={v.id,v.station,view.ware,false,view.state,view.at,view.id,index,'remove'}
   return assert(X4LAN_UI_REPLAY_CORE.encode_call(args,9,p.replay.ctx))
  end
  assert(entry.ware==ware and dismantle==(view.ware~=nil))
  assert((dismantle and entry.normalcraftableamount or entry.craftableamount)>0)
 end
 assert(not view.ware or view.ware==ware)
 assert(env.Helper.modQualities[entry.quality].price==price)
 local charge=false
 if not m.isplayerowned then
  charge=price*m.moddingdiscounts.totalfactor
  assert(charge>=0 and env.GetPlayerMoney()>=charge)
 end
 local args={v.id,v.station,ware,charge,view.state,view.at}
 if index then args[7],args[8]=view.id,index end
 return assert(X4LAN_UI_REPLAY_CORE.encode_call(args,#args,p.replay.ctx))
end
-- Both the material check and the event must refer to the buyer's inventory.
-- Leave that player's scope on every return path, including a failed X4 read.
local function as_crafter(p,slot,fn,...)
 local gate=p.gate
 if slot~=1 and (not gate.mpp_scope or not gate.mpp_unscope or gate.mpp_scope(slot)~=1) then return false end
 local ok,value=pcall(fn,...)
 if slot~=1 and gate.mpp_unscope(slot)~=1 then gate.ui_replay_fail('mpp_leave');return false end
 return ok,value
end
local function mod_review(S,p,slot,tick,args,n,targetbytes,recipe,payment,mode)
 local weapon=mode=='weapon' or mode=='weapon_remove'
 local shield=mode=='shield' or mode=='shield_remove'
 local remove=mode=='weapon_remove' or mode=='shield_remove'
 assert(not mode or weapon or shield)
 if remove then
  assert(n==9 and args[9]=='remove' and args[4]==false and recipe=='' and payment=='')
  recipe=args[3]
 else assert(n==(mode and 8 or 6) and args[3]==recipe) end
 assert(not p.factions and type(recipe)=='string' and recipe~='')
 local env,C,ffi=p.env,p.C,require('ffi')
 local ship,id=mod_id(env,args[1])
 assert(not sold(S,tick,ship))
 local yard,station=mod_id(env,args[2])
 local charge,expected,seen=args[4],args[5],args[6]
 assert(type(seen)=='number' and seen>=0 and seen%1==0 and seen<=tick)
 local key,target=ship,id
 if weapon then key,target=mod_id(env,args[7])
 elseif shield then
  assert(mod_id(env,args[7])==ship and args[8]=='')
  key='shield/'..ship
 end
 assert(not S.mod_changes[key] or S.mod_changes[key]<seen)
 local native=ffi.new('uint64_t[1]')
 assert(type(targetbytes)=='string' and #targetbytes==8)
 ffi.copy(native,targetbytes,8)
 local s,y=env.ConvertIDTo64Bit(id),env.ConvertIDTo64Bit(station)
 assert(native[0]~=0 and native[0]==env.ConvertIDTo64Bit(target))
 local owner,docked=env.GetComponentData(id,'owner','isdocked')
 assert(owner=='player' and docked and C.IsComponentOperational(s))
 assert(C.GetTopLevelContainer(s)==y and C.CanContainerEquipShip(y,s))
 local family=shield and 'ShieldMod' or weapon and 'WeaponMod' or 'ShipMod'
 local actual,ware
 if weapon then
  local index=args[8]
  assert(type(index)=='number' and index%1==0 and index>=1 and index<=tonumber(C.GetNumUpgradeSlots(s,'','weapon')))
  assert(C.GetUpgradeSlotCurrentComponent(s,'weapon',index)==native[0] and C.IsComponentOperational(native[0]))
  actual,ware=weapon_state(p,native[0])
 elseif shield then actual,ware=shield_state(p,s)
 else actual,ware=mod_state(p,s) end
 assert(actual==expected and (not ware or ware==recipe))
 if remove then
  assert(ware==recipe)
  return {key=key,family=family}
 end
 if weapon then assert(C.CheckWeaponModCompatibility(native[0],recipe))
 elseif shield then assert(C.CheckGroupedShieldModCompatibility(s,s,'',recipe)) end
 local kind,quality,parts=env.GetWareData(recipe,'modclass','modquality','resources')
 assert(kind==(mode or 'ship') and #parts>0)
 local free,discounts=env.GetComponentData(station,'isplayerowned','moddingdiscounts')
 if free then
  assert(payment=='' and charge==false)
 else
  assert(free==false and type(charge)=='number' and charge>=0)
  local pay,count=X4LAN_UI_REPLAY_CORE.decode_call(payment,p.replay.ctx)
  assert(count==2 and pay[1]==charge and mod_id(env,pay[2])==yard)
  local factor=1
  for _,discount in ipairs(discounts) do factor=factor-discount.amount/100 end
  assert(charge==env.Helper.modQualities[quality].price*factor and charge<=env.GetPlayerMoney())
 end
 local ok,enough=as_crafter(p,slot,function()
  local inventory=env.GetPlayerInventory()
  local needs={}
  for _,part in ipairs(parts) do
   -- The menu permits a reroll of the same installed recipe using its
   -- recovered primary part. All ordinary ingredients must still be held.
   if not (ware and env.GetWareData(part.ware,'isprimarymodpart')) then
    local amount=(needs[part.ware] or 0)+part.amount
    if amount>tonumber((inventory[part.ware] or {}).amount or 0) then return false end
    needs[part.ware]=amount
   end
  end
  return true
 end)
 assert(ok and enough)
 return {key=key,id=target,ware=recipe,family=family}
end

-- p: gate, C (ffi.C), env (the Lua globals), log, mask, replay (the replay core's session: codec context, ops, extras),
-- own_slot, slots (configured player count), factions (factions mode) or nil, notify(text) or nil, local_mark or nil, script (by absolute tick) or nil,
-- fund {tick, amount} or nil, menus() -> the stock menu tables (Menus).
function K.session(p)
 local gate,env,log,R=p.gate,p.env,p.log,p.replay
 local build,assets=K.parts(p.mask)
 if build and assets and not p.factions then
  pcall(require('ffi').cdef,'UniverseID GetContextByClass(UniverseID,const char*,bool);')
 end
 local function native_linux() return type(gate.platform)=='function' and gate.platform()=='linux' end
 local core=assert(X4LAN_UI_REPLAY_CORE,'ui build: the replay core first')
 local S={applying=false,captured=0,refused=0,scopes=0,batches=0,wrapped={},guarded={},build=build,assets=assets,plots={},p=p}
 S.mod_changes={}
 local function on(id) local f=K.LUA_FAMILY[id];return (f=='build' and build) or (f=='assets' and assets) end
 local own_slot=p.own_slot or 1
 -- every line this family puts on the screen is also a row (UI_BUILD_NOTICE): a proof counts them
 if p.notify and not p.notify_rows then
  local shown=p.notify
  p.notify=function(text) log('UI_BUILD_NOTICE tick='..tostring(S.tick or '-')..' text='..tostring(text));return shown(text) end
  p.notify_rows=true
 end
 -- What is refused of this player: the row, and at most one chat line per kind per minute (the replay core's S.say).
 local function word(text,kind)
  if p.notify then pcall(p.notify,text) end
  if R and R.say then pcall(R.say,text,kind or 'build_refused') end
 end
 local trade=math.floor(p.mask/K.ORDER_FAMILY.trade)%2==1
 -- The order entries a hire needs, opened in the order block when their calls are all captured.
 if build and R and R.unblocked then
  for entry,needs in pairs(K.UNBLOCK) do if K.has_all(p.mask,needs) then R.unblocked[entry]=true end end
 end
 -- Stock functions, once per Lua state: the replay core's when it keeps them, else the global as it is now.
 local stock=env.X4LAN_UI_BUILD_STOCK
 if not stock then
  stock={}
  local kept=env.X4LAN_UI_REPLAY_STOCK or {}
  for id,name in ipairs(K.LUA) do if id~=5 then stock[name]=kept[name] or env[name] end end
  stock.AddUITriggeredEvent=kept.AddUITriggeredEvent or env.AddUITriggeredEvent
  env.X4LAN_UI_BUILD_STOCK=stock
 end
 S.stock=stock
 local notice_at,sale_notice_at
 -- this client's batch that went out (gate.ui_build_flush): one of many parts is being sent (K.SEND_NOTICE_PARTS)
 local function sent()
  if not gate.ui_build_sent then return end
  local parts,seq,bytes=gate.ui_build_sent()
  if not parts then return end
  if parts<K.SEND_NOTICE_PARTS then return end   -- a short batch: no notice (an earlier long one keeps its own)
  S.sending={parts=parts,seq=seq,at=S.tick or 0}
  -- bytes: the parts' data (check and batch); the step its first part arrives is in UI_BUILD_SENT / UI_BUILD_WHOLE
  log('UI_BUILD_SENDING tick='..tostring(S.tick or '-')..' parts='..parts..' seq='..tostring(seq)..' bytes='..tostring(bytes or '-'))
  if K.SEND_NOTICES and p.notify then pcall(p.notify,K.sending_text(0,parts)) end
 end
 S.sent=sent
 local function lost(tick,why)
  log('UI_BUILD_SEND_LOST tick='..tostring(tick)..' slot='..own_slot..' why='..tostring(why))
  S.sending=nil
  if S.plan_waiting then S.plan_waiting.cancel();S.plan_waiting=nil end
  word(K.SEND_LOST)
 end
 local function refuse(what,why,tick)
  S.refused=S.refused+1
  log('UI_BUILD_REFUSED tick='..tostring(tick or '-')..' op='..what..' why='..tostring(why))
  if what=='SellPlayerShip' or why=='incomplete_sale' or why=='sale_limit' then
   -- One rejected confirmation can produce a refusal for every selected ship.
   local at=tick or S.tick or 0
   if sale_notice_at~=at then
    sale_notice_at=at
    word(why=='other_slot_ship' and K.OTHER_SHIP_REFUSED or K.SALE_INCOMPLETE,'sale_refused')
   end
   return
  end
  if p.long and X4LAN_UI_REPLAY_CORE.LENGTH_WHY[tostring(why)] then   -- long transfers: only the memory bounds, with their numbers
   word(K.LONG_TOO_LARGE,X4LAN_UI_REPLAY_CORE.refusal_kind('build',what))
   return
  end
  if R and R.tell_length and X4LAN_UI_REPLAY_CORE.LENGTH_WHY[tostring(why)] then return R.tell_length('build',what) end   -- too large: the line for length
  if p.notify and (not notice_at or (tick or 0)-notice_at>=K.NOTICE_TICKS) then
   notice_at=tick or 0
   local other=tostring(why)=='other_slot_ship' and K.OTHER_SHIP_REFUSED or nil
   pcall(p.notify,other or 'Multiplayer: '..what..' is not shared for your slot yet - nothing happened.')
   if R and R.say then R.say(other or 'That could not be sent to the other players: nothing happened.',X4LAN_UI_REPLAY_CORE.refusal_kind('build',what)) end
  end
 end
 -- A Lua record into this client's open batch (the native half orders it with the claimed calls); inside a construction
 -- or ship-config scope it is marked as such (factions mode: the slot's own faction pays or signals hull repairs at apply).
 local function add(id,...)
  local args,selection={...}
  if id==2 and select(3,...)=='sellship' and not native_linux() then
   local valid,bytes,station=pcall(sale_selection,S,env,...)
   if not valid then
    return refuse(K.LUA[id],'incomplete_sale',S.tick)
   end
   -- A plain number would travel as a scalar. Resolve this yard on each client instead.
   if type(args[2])~='userdata' then args[2]=station end
   selection=bytes
  end
  local n=select('#',...)
  if id==1 and S.mod_capture then
   -- The menu can supply a plain number here. The station must be resolved
   -- on the receiving client, just like the station in the offer.
   local ok,key,station=pcall(mod_id,env,args[2])
   if not ok or n~=2 then return refuse(K.LUA[id],'mod_payment',S.tick) end
   args[2]=station
  end
  if (id==1 or id==2) and budget_scope(S.scope) and not p.factions then
   -- The menu just subtracted the current balance from its target. Keep
   -- that starting point with the signed transfer, across arbitrary delay.
   local ok,before=pcall(storage_money,env,args[2])
   if not ok or n~=2 then return refuse(K.LUA[id],'balance_unavailable',S.tick) end
   args[3],args[4],n=BUDGET,before,4
  end
  if id==1 and n==2 and S.refit_quote and S.scope=='ShipConfigurationMenu.buttonConfirm' then
   local ok,q=pcall(S.refit_quote,args[1])
   if ok and q then
    args[3],args[4],args[5],n=MIXED,q.hull,q.equipment,5
    log('UI_BUILD_REPAIR_QUOTE tick='..tostring(S.tick)..' hull='..q.hull..' equipment='..q.equipment..' total='..args[1])
   end
  end
  local hex,why=core.encode_call(args,n,R.ctx)
  if not hex then return refuse(K.LUA[id],why) end
  local scope=S.scope and K.CONSTRUCTION[S.scope] and 1 or 0
  local ok,native_why
  if selection then
   ok,native_why=gate.ui_build_add(id,hex,scope,selection)
  else ok,native_why=gate.ui_build_add(id,hex,scope) end
  if ok==1 then S.captured=S.captured+1 else refuse(K.LUA[id],native_why) end
 end
 S.add=add
 -- SetComponentName (assets): any rename a person's menu makes (ships, stations, the player's own name).
 if assets and stock.SetComponentName then
  env.SetComponentName=function(...)
   if S.applying or gate.ui_replay_local()~=1 then return stock.SetComponentName(...) end
   if K.other_ship(p,(...),own_slot) then return refuse('SetComponentName','other_slot_ship',S.tick) end
   add(3,...)
  end
 end
 -- A commit scope around a stock menu function: money and the repair signal join the batch, the batch goes out at its end.
 local function capture(id,saved)
  if id==4 then
   return function(...)
    local _,signal=...
    if signal~=K.REPAIR_SIGNAL or S.applying or gate.ui_replay_local()~=1 then return saved(...) end
    add(4,...)
   end
  end
  return function(...)
   if S.applying or gate.ui_replay_local()~=1 then return saved(...) end
   add(id,...)
  end
 end
 -- Why a scope must not run at all on this client (nothing ran anywhere; a row and the info line), or nil.
 local function scope_refusal(name)
  if p.factions and own_slot>=2 then
   if not K.CONSTRUCTION[name] then return 'factions' end
   if not trade then return 'needs_trade' end
  end
  -- The credit belongs to build, SellPlayerShip to assets. With either missing the click
  -- could otherwise reach a different money handler or send just one half of the sale.
  if (name=='MapMenu.buttonSellShips' or name=='script.sell') and not native_linux() then
   if not build then return 'needs_build' end
   if not assets then return 'needs_assets' end
  end
  local ok,missing=K.has_all(p.mask,K.HIRE[name])
  if not ok then return 'needs_'..missing end
 end
 S.scope_refusal=scope_refusal
 function S.with_scope(name,fn,...)
  if S.scope or gate.ui_replay_local()~=1 then return fn(...) end
  local refused=scope_refusal(name)
  if refused then return refuse(name,refused) end
  local saved={}
  local kind=...
  local dismantle=name=='ShipConfigurationMenu.buttonDismantleMod'
  local shield=kind=='shield' and select(dismantle and 4 or 6,...)==''
  local remove=dismantle and (kind=='weapon' or shield)
  local install=name=='ShipConfigurationMenu.buttonInstallMod' and (kind=='ship' or kind=='weapon' or shield)
  if (install or remove) and not p.factions and not native_linux() then
   if not (build and assets and (remove or stock.AddUITriggeredEvent)) then return refuse(name,'mod_scope',S.tick) end
   local ok,hex=pcall(mod_offer,S,p,S.mod_menu,remove,...)
   if not ok then
    log('UI_BUILD_MOD_UNAVAILABLE tick='..tostring(S.tick)..' reason='..tostring(hex))
    return refuse(name,'mod_offer',S.tick)
   end
   -- Start a fresh batch for either a single removal or the existing
   -- sequence of dismantle, optional payment and install.
   gate.ui_build_flush()
   sent()
   local added,why=gate.ui_build_add(5,hex,0)
   if added~=1 then return refuse(name,why,S.tick) end
   S.captured=S.captured+1
   if install then
    S.mod_capture=true
    saved.AddUITriggeredEvent=env.AddUITriggeredEvent
    env.AddUITriggeredEvent=function(screen,event,...)
     if screen=='ShipConfigurationMenu' and event=='modinstalled' then return end
     return saved.AddUITriggeredEvent(screen,event,...)
    end
   end
  end
  S.scope=name;S.scopes=S.scopes+1
  for id,global in ipairs(K.LUA) do
   if id~=3 and id~=5 and on(id) and env[global] then saved[global]=env[global];env[global]=capture(id,env[global]) end
  end
  local results=X4LAN_UI_REPLAY_CORE.held(env,fn,...)   -- a frame of ours stays under it (X4's restricted functions)
  for global,f in pairs(saved) do env[global]=f end
  S.scope,S.sale_ship,S.mod_capture=nil,nil,nil
  gate.ui_build_flush()
  sent()
  if not results[1] then error(results[2],0) end
  return unpack(results,2,results.n)
 end
 -- The stock menus' commit functions, wrapped once each menu exists (the handlers look them up at display time).
 local function wrap_menus()
  local menus=p.menus and p.menus() or {}
  for _,menu in ipairs(menus) do
   local names=type(menu)=='table' and K.SCOPES[menu.name]
   if names and not S.wrapped[menu.name] then
    S.wrapped[menu.name]=true
    if build and menu.name=='MapMenu' then S.sale_menu=menu;K.watch_plot_pick(S,p,menu) end
    if build and not p.factions and not native_linux() and menu.name=='ShipConfigurationMenu' then
     watch_refit(S,p,menu)
     if assets then S.mod_menu=menu;watch_mod(S,p,menu) end
    end
    local count=0
    for _,name in ipairs(names) do
     local orig=menu[name]
     if type(orig)=='function' then
      local scope=menu.name..'.'..name
      local after=K.AFTER[scope]
      local hold=K.HOLD[scope]
      menu[name]=function(...)
       if hold and gate.ui_replay_local()==1 and K.confirm_hold(S,menu,scope,pack(...)) then return end
       if after then S.click_changes=menu.haschanges and true or false end
       local results=pack(S.with_scope(scope,orig,...))
       if after and gate.ui_replay_local()==1 then pcall(after,menu,S) end
       return unpack(results,1,results.n)
      end
      count=count+1
     end
    end
    -- the menu closes with a held Confirm: it goes out now (queued behind the plan on its way), before the stock close
    local close=K.HOLD_CLOSE[menu.name]
    local close_orig=close and menu[close]
    if type(close_orig)=='function' then
     menu[close]=function(...)
      if S.confirm_held and S.confirm_held.menu==menu then
       local ok,why=pcall(K.confirm_release,S,'close')
       if not ok then log('UI_BUILD_MENU_ERROR tick='..tostring(S.tick or '-')..' confirm why='..tostring(why)) end
      end
      if S.old_draft and S.old_draft.menu==menu then S.old_draft=nil end
      if S.station_deferred and S.station_deferred.menu==menu then S.station_deferred=nil end
      return close_orig(...)
     end
    end
    log('UI_BUILD_SCOPES menu='..menu.name..' functions='..count)
   end
   local guards=type(menu)=='table' and K.GUARDS[menu.name]
   if guards and not S.guarded[menu.name] then
    S.guarded[menu.name]=true
    for name,why in pairs(guards) do
     local orig=menu[name]
     if type(orig)=='function' then
      local entry=menu.name..'.'..name
      menu[name]=function(...)
       local reason=gate.ui_replay_local()==1 and why(menu,...)
       if reason then refuse(entry,reason,S.tick);return 0 end
       return orig(...)
      end
     end
    end
   end
  end
 end
 -- The construction editor submits an independent payment to build storage.
 -- Use the map's debit rule in apply order, even with trade replay disabled.
 local function storage_balance(slot,name,args)
  local trade=X4LAN_UI_TRADE
  local key=trade.id_text(env,args[2])
  if not p.C.IsComponentClass(env.ConvertStringTo64Bit(key),'buildstorage') then
   if args[3]==BUDGET then return 'balance_unavailable' end
   return
  end
  if args[3]==BUDGET then
   local before,amount=args[4],budget_cents(args[1])
   if type(before)~='number' or before<0 or before>=2^53 or before%1~=0 then return 'balance_unavailable' end
   local target=before+(name=='TransferMoneyToPlayer' and -amount or amount)
   if target<0 or target>=2^53 then return 'balance_unavailable' end
   local current=storage_money(env,args[2])
   if current==target or current~=before then
    local why=current==target and 'budget_reached' or 'budget_changed'
    return why..' storage='..key..' before='..budget_text(before)..' target='..budget_text(target)..' current='..budget_text(current)
   end
  end
  return trade.check_balance(gate,env,slot,name,args,env.GetPlayerMoney)
 end
 -- A Lua record at its apply: the stock function with the decoded arguments (canonical, every client).
 local function run_lua(id,hex,slot,linked,targets,tick,repair_paid,task,mod_payment,weapon)
  local name=K.LUA[id]
  local args,n=core.decode_call(hex,R.ctx)
  if id==5 then
   local label=weapon=='shield_remove' and 'ShieldModRemoval' or weapon=='shield' and 'ShieldModOffer' or
    weapon=='weapon_remove' and 'WeaponModRemoval' or weapon and 'WeaponModOffer' or 'ShipModOffer'
   if args then
    local ok,offer=pcall(mod_review,S,p,slot,tick,args,n,linked,targets,task,weapon)
    if ok then return true,label,nil,offer end
    log('UI_BUILD_MOD_CHANGED tick='..tick..' slot='..slot..' reason='..tostring(offer))
   elseif n=='mismatch' then gate.ui_replay_fail('ui_ref_mismatch')
   elseif n~='gone' then gate.ui_replay_fail('ui_build_lua_decode') end
   return false,label..' skipped=mod_changed','mod_changed'
  end
  if not args then
   if n=='gone' and id==2 and linked==1 and not p.factions then return false,name..' skipped=sale_price','sale_price' end
   if n=='mismatch' then gate.ui_replay_fail('ui_ref_mismatch') elseif n~='gone' then gate.ui_replay_fail('ui_build_lua_decode') end
   return false,name..' '..tostring(n)
  end
  if not stock[name] then return false,name..' missing' end
  local budget=(id==1 or id==2) and args[3]==BUDGET
  if budget then
   if n~=4 or p.factions or (linked~=0 and not (linked==nil and native_linux())) then
    return false,name..' skipped=balance_unavailable','balance_unavailable'
   end
   n=2 -- only the original amount and account reach X4
  end
  local mixed=id==1 and args[3]==MIXED
  if mixed and (n~=5 or linked~=2 or p.factions) then
   return false,name..' skipped=repair_changed','repair_changed'
  end
  -- The menu checked its shopping list at the click. Another pilot can spend
  -- that money before the order lands. X4 accepts a partial payment and would
  -- still credit the full amount to the new task, so check in the payer's
  -- current faction scope before the first transfer. Only linked wharf orders.
  local purchased,repair,licence
  if id==1 and linked==3 then
   local ok,reason,key=pcall(licence_review,S,p,tick,args,targets)
   if not ok then
    log('UI_BUILD_LICENCE_ERROR tick='..tick..' slot='..slot..' why='..tostring(reason))
    reason='plot_changed'
   end
   if reason then return false,name..' skipped='..reason,reason end
   licence=key
  end
  if id==4 and not repair_paid and not p.factions then
   local ok,reason,key=pcall(repair_review,S,p,tick,slot,nil,args)
   if not ok then reason='repair_changed' end
   if reason then return false,name..' skipped='..reason,reason end
   repair=key
  end
  if id==1 and linked==2 then
   local signal,why=core.decode_call(targets,R.ctx)
   if not signal then
    if why=='mismatch' then gate.ui_replay_fail('ui_ref_mismatch') elseif why~='gone' then gate.ui_replay_fail('ui_build_lua_decode') end
    return false,name..' skipped=repair_changed','repair_changed'
   end
   local ok,reason,key=pcall(repair_review,S,p,tick,slot,args,signal,task)
   if not ok then
    log('UI_BUILD_REPAIR_ERROR tick='..tick..' slot='..slot..' why='..tostring(reason))
    reason='repair_changed'
   end
   if reason then return false,name..' skipped='..reason,reason end
   repair=key
   if mixed then
    local checked,why,ships=pcall(refit_review,S,p,tick,task:sub(9,16))
    if not checked then why='refit_unavailable' end
    if why then return false,name..' skipped='..why,why end
    purchased,n=ships,2 -- quote fields are private to the replay
   end
  end
  if id==1 and linked==1 then
   if targets~=nil then
    local checked,reason,ships=pcall(refit_review,S,p,tick,targets)
    if not checked then
     log('UI_BUILD_REFIT_ERROR tick='..tick..' slot='..slot..' why='..tostring(reason))
     reason='refit_unavailable'
    end
    if reason then return false,name..' skipped='..reason,reason end
    purchased=ships
   end
   local ok,balance=pcall(env.GetPlayerMoney)
   local price=tonumber(args[1])
   balance=ok and tonumber(balance)
   if not (balance and price and price>0) then return false,name..' invalid_balance' end
   if not (price<=balance) then return false,name..' skipped=insufficient_funds',true end
  end
  -- The gate checks the following native sale records before the stock payment.
  -- Do not pay a quote left alone when the selected ship was refused at capture.
  -- The native Linux gate only replays Lua records. Its four-value step has no
  -- native selection to pair. Windows and Proton must still supply the marker.
  local lua_only=linked==nil and native_linux()
  if id==2 and not lua_only and ((args[3]=='sellship')~=(linked==1)) then
   if slot==own_slot and args[3]=='sellship' then word(K.SALE_REFUSED,'sale_refused') end
   return false,name..' skipped=unpaired_sale'
  end
  if id==2 and linked==1 and not p.factions then
   local checked,reason=pcall(refit_review,S,p,tick,targets,args,slot)
   if not checked then reason='refit_unavailable' end
   if reason then return false,name..' skipped='..reason,reason end
  end
  if budget or (linked==0 and (id==1 or id==2) and not p.factions and p.C.IsComponentClass) then
   local ok,reason=pcall(storage_balance,slot,name,args)
   if not ok then reason='balance_unavailable' end
   if reason then return false,name..' skipped='..reason,reason end
  end
  -- another player's ship is never this slot's to rename: refused at capture, skipped here on every client
  if name=='SetComponentName' and K.other_ship(p,args[1],slot) then return false,name..' skipped=other_slot_ship' end
  local ok,result=pcall(stock[name],unpack(args,1,n))
  if mod_payment then
   if not ok or result==false then return false,name..' skipped=payment_refused','mod_payment_refused' end
   return true,name..'('..tostring(args[1])..','..mod_id(env,args[2])..')'
  end
  if mixed and ok and result==false then return false,name..' skipped=payment_refused','repair_changed' end
  if licence then
   if not ok or result==false then return false,name..' skipped=plot_refused','plot_refused' end
   if S.licence_tick~=tick then S.licence_tick=tick;S.licences={} end
   S.licences[licence]=true
  end
  -- The stock credit normally returns nothing. An explicit refusal must not release the ships.
  if ok and id==2 and linked==1 and result==false then return false,name..' skipped=payment_refused' end
  if ok and repair then S.repaired[repair]=true end
  if ok and purchased then
   for ship in pairs(purchased) do S.equip_charged[ship]=true end
  end
  return ok,ok and name..'('..tostring(args[1])..','..tostring(args[2])..')' or name..' '..tostring(result)
 end
 -- A part at its apply (the replay core's S.apply, every client, slot and call order): the batch runs when whole.
 -- A batch's parts as they arrive, per slot (every client alike): its first part's step, parts and data bytes;
 -- K.part_head: seq, index, count (3 bytes; 5 for long transfers).
 S.rx=S.rx or {}
 function S.apply_part(slot,hex,tick)
  local seq,index=K.part_head(hex,p.long)
  local rx=S.rx[slot]
  if index==0 or not rx or rx.seq~=seq then rx={seq=seq,first=tick,parts=0,bytes=0};S.rx[slot]=rx end
  rx.parts=rx.parts+1;rx.bytes=rx.bytes+math.max(#hex/2-(p.long and 5 or 3),0)
  local whole,why=gate.ui_build_part(slot,hex,tick)   -- whole: why is then the batch's sequence
  if whole==nil then
   -- one row per lost batch: the later parts of a batch already dropped are dropped silently, alike everywhere
   if not (rx.dropped and index~=0) then
    log('UI_BUILD_DROPPED tick='..tick..' slot='..slot..' why='..tostring(why)..' seq='..tostring(seq)..' index='..tostring(index))
   end
   rx.dropped=true
   if slot==own_slot and S.sending then lost(tick,why) end
   return false,'dropped '..tostring(why)
  end
  if whole==0 then return true,'part' end
  -- The lab's map sale uses single-part batches. Record the actual received selection even on refusal.
  -- the batch is whole on every client at this step: its data bytes, parts and steps from its first part
  local tail=' bytes='..rx.bytes..' first='..rx.first..' steps='..(tick-rx.first)
  log('UI_BUILD_WHOLE tick='..tick..' slot='..slot..' seq='..tostring(why)..' parts='..rx.parts..tail)
  S.rx[slot]=nil
  if slot==own_slot and S.sending and (why==nil or why==S.sending.seq) then
   log('UI_BUILD_SENT tick='..tick..' parts='..S.sending.parts..' seq='..tostring(S.sending.seq)..tail)
   S.sending=nil
  end
  S.applying=true
  local summary,ok,seen=nil,true,{}
  local gone,refused,cancelled=false,false,false
  local unpaid_signal,paid_signal,dropped,sale_notice
  local mod
  while true do
   local kind,a,b,scope,linked,targets,task,weapon=gate.ui_build_step(slot,tick)
   if kind~='ran' or a~='SellPlayerShip skipped=unpaid' then sale_notice=nil end
   if kind=='claim' then
    local checked,decision,commit=pcall(claim_review,S,p,tick,a,b)
    if not checked then
     log('UI_BUILD_CLAIM_ERROR tick='..tick..' slot='..slot..' why='..tostring(decision))
     decision,commit=-3,nil
    end
    kind,a=gate.ui_build_step(slot,tick,decision)
    if kind=='ran' and a=='ClaimShip=1' and commit then
     local tracked=commit()
     log('UI_BUILD_CLAIM_SENT tick='..tick..' slot='..slot..' tracked='..tostring(tracked))
    end
   elseif kind=='captain' then
    local ok,review,commit=pcall(captain_review,S,p,tick,a,b,scope,linked)
    if not ok then
     log('UI_BUILD_CAPTAIN_ERROR tick='..tick..' slot='..slot..' why='..tostring(review))
     review,commit=-3,nil
    end
    kind,a=gate.ui_build_step(slot,tick,review)
    if kind=='ran' and a=='AssignHiredActor=ok' and commit then commit() end
   elseif kind=='crew' then
    local review,commit=1,nil
    if not p.factions then
     local ok
     ok,review,commit=pcall(crew_review,S,p.C,tick,a,b,scope,linked)
     if not ok then
      log('UI_BUILD_CREW_ERROR tick='..tick..' slot='..slot..' why='..tostring(review))
      review,commit=-3,nil
     end
    end
    kind,a=gate.ui_build_step(slot,tick,review)
    if kind=='ran' and a=='PerformCrewExchange2=ok' and commit then commit() end
   end
   if kind=='ran' then
    if mod and a=='Dismantle'..mod.family then
     -- Even a roll with identical values invalidates all older views.
     S.mod_changes[mod.key]=tick
    elseif mod and tostring(a):match('^Install'..mod.family..'[ =]') then
     -- The menu used to announce success as a separate unconditional
     -- replay record. Emit it here only after X4 actually installed it.
     if a=='Install'..mod.family..'=1' then
      local ok=as_crafter(p,slot,stock.AddUITriggeredEvent,'ShipConfigurationMenu','modinstalled',{mod.id,mod.ware})
      if not ok then gate.ui_replay_fail('ui_build_mod_event') end
      log('UI_BUILD_MOD_EVENT tick='..tick..' slot='..slot..' ware='..mod.ware..' ok='..tostring(ok))
     end
     mod=nil
    end
    if a=='SellPlayerShip' and b and not p.factions then
     if type(b)~='string' or #b~=8 then gate.ui_replay_fail('ui_build_sale')
     else note_sale(S,tick,b) end
    end
    log('UI_BUILD_APPLIED tick='..tick..' slot='..slot..' what='..tostring(a))
    -- A held Confirm has no native base yet. Releasing it now (on landing or close) would
    -- capture the other pilot's new base for an edit made before that pilot's commit.
    if S.confirm_held and slot~=own_slot and not p.factions then
     local task,_,_,id=tostring(a):match(K.PLAN_WHAT)
     if task=='1' and id==S.confirm_held.station then
      S.confirm_held=nil
      dropped=id
      log('UI_BUILD_CONFIRM_DROPPED tick='..tick..' station='..id..' why=plan_changed slot='..slot)
     end
    end
    -- A second player can still have the row when X4 rejects the same task.
    -- Keep the actual result and do not infer why X4 answered false.
    if a=='CancelConstruction=0' then refused=true
    elseif a=='CancelConstruction=1' then cancelled=true
    elseif tostring(a):find('CancelConstruction',1,true) and tostring(a):find('skipped=gone',1,true) then gone=true end
    if not sale_notice and slot==own_slot and p.notify and tostring(a):match('^SellPlayerShip skipped=') then
     -- One refused payment can skip several ships. The next quote resets this flag.
     sale_notice=true
     word(K.SALE_REFUSED,'sale_refused')
    end
    if not p.factions and slot==own_slot and p.notify and tostring(a):match('^ClaimShip[ =]') and a~='ClaimShip=1' then
     local message=a=='ClaimShip skipped=claim_pending' and 'A marine is already on the way.' or
      'Check the ship and your available marines.'
     word('Multiplayer: ship claim refused. '..message,'order_refused')
    end
    if not p.factions and slot==own_slot and p.notify and tostring(a):match('^AssignHiredActor skipped=') then
     local message=a=='AssignHiredActor skipped=person_changed' and 'The selected person is no longer available.' or
      a=='AssignHiredActor skipped=post_changed' and 'The captain post is no longer vacant.' or
      'Check the current crew and post.'
     word('Multiplayer: assignment refused. '..message,'crew_refused')
    end
    if slot==own_slot and p.notify and tostring(a):match('^PerformCrewExchange2[ =]') and a~='PerformCrewExchange2=ok' then
     local message=a=='PerformCrewExchange2 skipped=crew_full' and 'The destination has no room.' or
      a=='PerformCrewExchange2 skipped=crew_changed' and 'The selected crew is no longer available.' or
      'Check the current crew and capacity.'
     word('Multiplayer: crew transfer refused. '..message,'crew_refused')
    end
    local plot=tostring(a):match('^ReserveBuildPlot=(%d+)$')   -- the slot's newest plot (every client the same)
    if plot and plot~='0' then S.plots[slot]=plot end
    seen[#seen+1]=tostring(a)
   elseif kind=='lua' then
    -- factions mode, a construction record of slot 2+: its stock call runs in the slot's faction scope (the trade family's)
    local done,what,opened,declined=false,K.LUA[a]..' scope',nil,false
    if scope==1 then opened=gate.ui_trade_scope and gate.ui_trade_scope(slot) or -1 end
    local skip=unpaid_signal~=nil
    if skip then
     if a~=4 or b~=unpaid_signal then gate.ui_replay_fail('ui_build_repair') end
     what,unpaid_signal='SignalObject skipped=unpaid',nil
    elseif not opened or opened>=0 then
     local offer
     done,what,declined,offer=run_lua(a,b,slot,linked,targets,tick,paid_signal==b,task,mod and a==1,weapon)
     if a==5 then mod=offer
     elseif mod and a==1 and not done then mod=nil end
    end
    paid_signal=nil
    if a==1 and linked==2 then
     if done then paid_signal=targets else unpaid_signal=targets end
    end
    if opened and opened>=0 and gate.ui_trade_scope_end then gate.ui_trade_scope_end() end
    gate.ui_build_lua_done(slot,done and 1 or 0)
    log('UI_BUILD_APPLIED tick='..tick..' slot='..slot..' what='..tostring(what)..(opened==1 and ' scope' or '')..((done or declined or skip) and '' or ' result=error'))
    if declined=='sale_price' and slot==own_slot then
     sale_notice=true
     word('Multiplayer: ship sale cancelled. Check the current price and try again.','sale_refused')
    elseif declined and slot==own_slot and p.notify then
     local message='Multiplayer: ship order refused. The company no longer has enough money.'
     if a==5 and weapon=='shield_remove' then
      message='Multiplayer: check the main shield and its current modification. Nothing was dismantled.'
     elseif a==5 and weapon=='weapon_remove' then
      message='Multiplayer: check the weapon and its current modification. Nothing was dismantled.'
     elseif a==5 then
      message='Multiplayer: ship modification refused. Check the current slot, parts and price. Nothing was dismantled.'
     elseif declined=='mod_payment_refused' then
      message='Multiplayer: payment failed after dismantling. Check the modification slot and your inventory.'
     elseif a==2 and linked==1 then
      sale_notice=true
      message=declined=='sale_passenger' and
       'Multiplayer: ship sale cancelled. Another player is aboard a selected ship.' or
       declined=='sale_location' and
       'Multiplayer: ship sale cancelled. Could not check player locations. Try again.' or
       declined=='refit_pending' and
       'Multiplayer: a selected ship has a pending equipment order. No ships were sold.' or
       'Multiplayer: check the selected ships and their orders. No ships were sold.'
     elseif tostring(declined):match('^budget_reached ') then
      message='Multiplayer: the construction account already has the requested balance. No money was transferred.'
     elseif tostring(declined):match('^budget_changed ') then
      message='Multiplayer: the construction balance changed. Check the new amount and confirm again.'
     elseif declined=='balance_unavailable' or (linked==0 and a<=2) then
      message=X4LAN_UI_TRADE.money_refusal(declined)
     elseif declined=='plot_paid' then
      message='Multiplayer: this plot is already paid for. No further payment was made.'
     elseif declined=='plot_changed' then
      message='Multiplayer: check the plot and its current licence price. No payment was made.'
     elseif declined=='plot_funds' then
      message='Multiplayer: the company can no longer afford this plot licence.'
     elseif declined=='plot_refused' then
      message='Multiplayer: the licence payment failed. Check the plot and company balance.'
     elseif declined=='refit_pending' then
      message='Multiplayer: this ship already has an equipment order. No payment was made.'
     elseif declined=='refit_unavailable' then
      message='Multiplayer: a ship is no longer available for refitting. No payment was made.'
     elseif declined=='repair_pending' then
      message='Multiplayer: another repair for this ship was already confirmed. No payment was made.'
     elseif declined=='repair_done' then
      message='Multiplayer: the hull is already repaired. No payment was made.'
     elseif declined=='repair_changed' then
      message='Multiplayer: ship or repair price changed. Check the ship and try again. No payment was made.'
     end
     -- notify only records diagnostics. Give the acting pilot one actionable chat
     -- line through the existing per-kind cooldown, also when a sale was blocked
     -- before its hull records (which will then say skipped=unpaid).
     local kind=a==2 and linked==1 and 'sale_refused' or
      (linked==0 and a<=2) and 'trade_refused' or
      declined==true and 'purchase_refused' or 'build_refused'
     word(message,kind)
    end
    seen[#seen+1]=tostring(what)
   elseif kind=='done' then summary=a;break
   else ok=false;summary='stop '..tostring(a);break end
  end
  S.applying=false
  S.batches=S.batches+1
  if dropped then word('Multiplayer: another pilot changed this station. Your queued confirmation was cancelled. Reload the plan before confirming again.') end
  if slot==own_slot and (gone or refused) then
   word((refused or cancelled) and K.CANCEL_REFUSED or K.CANCEL_GONE)
  end
  -- each call of the batch to the menus' waits (the replay core's X4LAN_UI_MENUS: a page waiting for its own call)
  if R and R.menus then for _,what in ipairs(seen) do pcall(R.menus.applied,slot,K.OP_PART,true,what,tick) end end
  local shown,why=pcall(K.applied,S,p,slot,seen,dropped)
  if not shown then log('UI_BUILD_MENU_ERROR tick='..tick..' slot='..slot..' why='..tostring(why)) end
  return ok,summary
 end
 if R then
  R.ops=R.ops or {}
  R.ops[K.OP_PART]=S.apply_part
 end
 -- Test money (native_gate_ui_build_fund): the probe's own frame, every client at the same tick.
 local funded=false
 local function fund(tick)
  if funded or not p.fund or tick<p.fund.tick then return end
  funded=true
  p.C.AddPlayerMoney(p.fund.amount)
  log('UI_BUILD_FUND tick='..tick..' amount='..p.fund.amount..' money='..tostring(env.GetPlayerMoney and env.GetPlayerMoney()))
 end
 local script=p.script or {}
 local function run_script(tick)
  for _,e in ipairs(script[tick] or {}) do
   if p.local_mark then p.local_mark(0) end   -- as a person's click: not the probe's own frame
   local ok,result=pcall(e.call,S)
   if p.local_mark then p.local_mark(1) end
   log(string.format('UI_BUILD_SCRIPT tick=%d op=%s ok=%s result=%s',tick,tostring(e.op),tostring(ok),tostring(result)))
  end
 end
 -- The families' part of the probe's frame (the replay core's S.frame, after its own): the receipt joins the pilot receipt.
 function S.frame(tick)
  S.tick=tick
  -- The stock Cancel confirmation reloads the construction map. A loadout page has
  -- its own haschanges flag and cannot acknowledge a new station plan.
  local draft=S.old_draft
  if draft and not draft.menu.loadoutMode and draft.menu.haschanges==false then S.old_draft=nil end
  if not (R and R.wraps_idle) then wrap_menus() end
  fund(tick)
  -- this player's new plot, landed in this frame's apply: selected as its click (K.plot_select)
  local selected,swhy=pcall(K.plot_select,S,p)
  if not selected then log('UI_BUILD_MENU_ERROR tick='..tick..' plot_select why='..tostring(swhy)) end
  -- the player's plots, fully paid or not: read once at the start, then at the tick after each burst of plot calls
  if build and not p.factions and (not S.plot_paid or (S.plot_paid_at and tick>=S.plot_paid_at)) then
   S.plot_paid_at=nil
   local checked,cwhy=pcall(K.plot_paid_check,S,p,tick)
   if not checked then S.plot_paid=S.plot_paid or {};log('UI_BUILD_MENU_ERROR tick='..tick..' plot_paid why='..tostring(cwhy)) end
  end
  -- the open menus read the plot again: as this player's click too (the stock plot record may pay: K.as_click)
  if S.plot_settle and env.getElapsedTime and env.getElapsedTime()>=S.plot_settle then
   S.plot_settle=nil
   local ok,settled,why=pcall(K.as_click,p,K.plot_settled,S,p,env.getElapsedTime())
   if not ok or not settled then log('UI_BUILD_MENU_ERROR tick='..tick..' plot why='..tostring(ok and why or settled)) end
  end
  local pending=S.station_deferred
  if pending then
   local m=K.shown_menu(p,'StationConfigurationMenu')
   if m~=pending.menu or m.container~=pending.container then S.station_deferred=nil
   elseif not m.haschanges and not m.loadoutMode then
    -- Give builders_frame the same chance to request an immediate update as after a normal replay.
    K.station_refresh(S,m,env.getElapsedTime and env.getElapsedTime()+0.2 or 0)
   end
  end
  if R and R.applied_world~=S.world_seen then
   S.world_seen=R.applied_world
   local station=K.shown_menu(p,'StationConfigurationMenu')
   if station and env.getElapsedTime then K.station_refresh(S,station,env.getElapsedTime()+0.2) end
  end
  local read,rwhy=pcall(K.plot_reader,S,p)
  if not read then log('UI_BUILD_MENU_ERROR tick='..tick..' plot_reader why='..tostring(rwhy)) end
  local counted,bwhy=pcall(K.builders_frame,S,p,tick)
  if not counted then log('UI_BUILD_MENU_ERROR tick='..tick..' builders why='..tostring(bwhy)) end
  local drawn,why=pcall(K.overview_frame,S,p,R,env.getElapsedTime and env.getElapsedTime() or 0,tick)
  if not drawn then log('UI_BUILD_MENU_ERROR tick='..tick..' overview why='..tostring(why)) end
  run_script(tick)
  -- a Confirm held while this player's plan was on its way: that one landed or was lost, the held one goes out now
  if S.confirm_held and not S.sending then
   local ok,cwhy=pcall(K.confirm_release,S,'landed')
   if not ok then log('UI_BUILD_MENU_ERROR tick='..tick..' confirm why='..tostring(cwhy)) end
  end
  gate.ui_build_flush()
  sent()
  -- a partial batch with no part for a long time (its player left): dropped on every client at this step
  local swept=gate.ui_build_sweep and gate.ui_build_sweep(tick) or 0
  if swept>0 then
   log('UI_BUILD_SWEPT tick='..tick..' slots='..swept)
   if S.sending and math.floor(swept/2^(own_slot-1))%2==1 then lost(tick,'stall') end
  end
  -- this player's own plan on the way: how much of it has arrived
  if S.sending and tick-S.sending.at>=K.SEND_NOTICE_TICKS and tick%K.SEND_NOTICE_TICKS==0 then
   local arrived,parts=nil,nil
   if gate.ui_build_transfer then arrived,parts=gate.ui_build_transfer(own_slot) end
   log('UI_BUILD_SENDING_PART tick='..tick..' arrived='..tostring(arrived or 0)..' parts='..tostring(parts or S.sending.parts))
   if K.SEND_NOTICES and p.notify then pcall(p.notify,K.sending_text(arrived or 0,parts or S.sending.parts)) end
  end
  local rows=gate.ui_build_refusals()
  if rows then for at,what,why in rows:gmatch('(%d+):([%w_]+):([%w_]+)') do
   refuse(what,why,tonumber(at))
   -- a Confirm refused at the click: nothing will land, the menu keeps the person's plan (no reload)
   if what=='SetConstructionSequenceFromConstructionMap' and S.plan_waiting then S.plan_waiting.cancel();S.plan_waiting=nil end
  end end
  if tick%120==0 then log('UI_BUILD_STATUS tick='..tick..' '..tostring(gate.ui_build_status())) end
  if tick%600==0 and S.limits then
   local L=S.limits
   log(string.format('UI_OVERVIEW_LIMITS_STATUS tick=%d draws=%d kept=%d sent=%d shown=%d',tick,L.draws,L.kept,L.sent,L.shown))
  end
  local money=env.GetPlayerMoney and env.GetPlayerMoney() or -1
  return '|'..assert(gate.ui_build_frame(tick),'ui build receipt unavailable')..':M'..string.format('%.0f',money)
 end
 if R then
  R.extras=R.extras or {}
  R.extras[#R.extras+1]=S.frame
 end
 return S
end

-- Script ops for runs without people (native_gate_ui_build_script, ticks relative to the window start), through the same
-- stock entries a person's menu calls, inside the same commit scopes.
function K.script(plan,start,tools)
 local by={}
 -- A station: 'plot' = this slot's newest plot (the apply's ReserveBuildPlot answer), else a saved ID; a decimal runtime ID.
 local function station_of(S,ref)
  if ref=='plot' then return assert(S.plots[tools.own_slot or 1],'ui build script: no plot reserved yet') end
  return (tostring(tools.saved_id(ref)):gsub('ULL$',''))
 end
 for _,e in ipairs(plan or {}) do
  local at,op=start+e[1],e[2]
  local call
  if op=='rename' then call=function() tools.env.SetComponentName(tools.slot_lua(e[3]),e[4]);return 'lua' end
  -- buttonConfirm of the ship configuration at a shipyard/wharf: pay, build with the station's generated loadout, record
  -- what was paid on the build task (the token the native half answered).
  elseif op=='buy' then call=function(S)
    return S.with_scope('script.buy',function()
     local station=tools.saved_id(e[3]);local price=e[5]
     tools.env.TransferPlayerMoneyTo(price,station)
     local loadout=tools.loadout(station,e[4])
     local crew=tools.ffi.new('CrewTransferInfo2')
     local info=tools.ffi.new('AddBuildTask6Container')
     local id=tools.C.AddBuildTask6(station,0,e[4],loadout,price,crew,false,e[6] or '',info)
     if id~=0 then tools.C.SetBuildTaskTransferredMoney(id,price) end
     return tostring(id)   -- exact: the token is above 2^53
    end) end
  -- The same button for a ship that is docked at the shipyard, wharf or equipment dock ("Upgrade / repair ship"):
  -- {t,'refit',station,ship,price[,level]}: the station's generated loadout for that hull at `level` (1: the high
  -- preset) as the upgrade plan, paid and ordered as buttonConfirm does (menu.repairandupgrade's AddBuildTask6 with the
  -- ship as its object). ship: a slot number or a saved ID.
  elseif op=='refit' then call=function(S)
    return S.with_scope('script.buy',function()
     local station=tools.saved_id(e[3]);local price=e[5]
     local ship=type(e[4])=='number' and tools.slot_id(e[4]) or tools.saved_id(e[4])
     local macro=tools.env.GetComponentData(type(e[4])=='number' and tools.slot_lua(e[4]) or tools.saved_lua(e[4]),'macro')
     tools.env.TransferPlayerMoneyTo(price,station)
     local loadout=tools.loadout(station,macro,ship,e[6] or 1)
     local crew=tools.ffi.new('CrewTransferInfo2')
     local info=tools.ffi.new('AddBuildTask6Container')
     local id=tools.C.AddBuildTask6(station,ship,macro,loadout,price,crew,false,'',info)
     if id~=0 then tools.C.SetBuildTaskTransferredMoney(id,price) end
     return tostring(id)..' macro='..tostring(macro)
    end) end
  -- The map's "Sell ships" confirm for one ship that is docked at the shipyard or wharf (MapMenu.buttonSellShips, a
  -- commit scope): {t,'sell',station,ship}: the ship's value from the station to the player, then SellPlayerShip.
  -- ship: a slot number or a saved ID.
  elseif op=='sell' then call=function(S)
    return S.with_scope('script.sell',function()
     pcall(tools.ffi.cdef,'void SellPlayerShip(UniverseID shipid, UniverseID shipyardid);')
     local station=tools.saved_id(e[3])
     -- a slot's ship as the 64-bit ID the Lua calls take (slot_id's FFI value gives GetTotalValue nothing: no payment)
     local ship=type(e[4])=='number' and tools.slot_id(e[4]) or tools.saved_id(e[4])
     if type(e[4])=='number' then ship=tools.env.ConvertStringTo64Bit((tostring(ship):gsub('ULL$',''))) end
     local price=tools.env.GetTotalValue(ship,true,station)
     S.sale_ship=ship
     tools.env.TransferMoneyToPlayer(price,station,'sellship')
     tools.C.SellPlayerShip(ship,station)
     return string.format('sold price=%.0f',tonumber(price) or -1)
    end) end
  -- The ship configuration's Confirm with a repair for a ship that is docked at the shipyard, wharf or equipment
  -- dock (menu.repairandupgrade): {t,'repair',station,ship}: the repair's price to the station, then the station's
  -- signal 'repairs_initiate' with the ship (the whole hull, no single components). ship: a slot or a saved ID.
  elseif op=='repair' then call=function(S)
    return S.with_scope('script.repair',function()
     pcall(tools.ffi.cdef,'int64_t GetRepairPrice(UniverseID componenttorepairid, UniverseID containerid);')
     local station=tools.saved_id(e[3])
     local ship=type(e[4])=='number' and tools.slot_id(e[4]) or tools.saved_id(e[4])
     local lua=type(e[4])=='number' and tools.slot_lua(e[4]) or tools.saved_lua(e[4])
     local price=tonumber(tools.C.GetRepairPrice(ship,station))
     tools.env.TransferPlayerMoneyTo(price,station)
     tools.env.SignalObject(station,'repairs_initiate',lua,{100,{}})
     return string.format('repair price=%.0f',price)
    end) end
  -- the map's plot placement: ReserveBuildPlot (answers 0 here, the plot appears at the apply)
  elseif op=='plot' then call=function()
    local pos=tools.ffi.new('UIPosRot',{e[4],e[5],e[6],0,0,0})
    return tostring(tools.C.ReserveBuildPlot(tools.saved_id(e[3]),'player','factory',pos,e[7]*1000,e[7]*1000,e[7]*1000)) end
  elseif op=='dismantle' then call=function() tools.C.DismantleShipMod(tools.slot_id(e[3]));return 'ffi' end
  elseif op=='exchange' then call=function()
    local r=tools.C.PerformCrewExchange2(tools.slot_id(e[3]),tools.slot_id(e[4]),nil,0,nil,0,0,0,false,false)
    return 'reason='..tools.ffi.string(r.reason) end
  -- Station construction (reports/LOCKSTEP-UI-CONSTRUCT-20261101.txt). The station configuration's confirm as a record
  -- of its own: {t,'plan',station,'macro,connection,pred,predconnection,x,y,z;...'} ('-' none; the identity rotation).
  elseif op=='plan' then call=function(S)
    return S.with_scope('script.plan',function()
     local ok,why=tools.gate.ui_build_plan(station_of(S,e[3]),e[4])
     return ok==1 and 'plan' or 'refused='..tostring(why)
    end) end
  -- The construction budget (buttonConfirmMoney): money to the station's build storage.
  elseif op=='budget' then call=function(S)
    return S.with_scope('script.budget',function()
     local station=tools.env.ConvertStringTo64Bit(station_of(S,e[3]))
     local storage=tools.env.GetComponentData(station,'buildstorage')
     if not storage or storage==0 then return 'no_buildstorage' end
     tools.env.TransferPlayerMoneyTo(e[4],tools.env.ConvertStringTo64Bit(tostring(storage)))
     return 'budget'
    end) end
  -- Hiring a builder for a station (the map's selectCV): the fee when the builder is not the player's, then its order.
  elseif op=='hire' then call=function(S)
    return S.with_scope('script.hire',function()
     local builder=tools.saved_id(e[3])
     if not tools.env.GetComponentData(builder,'isplayerowned') then tools.env.TransferPlayerMoneyTo(tonumber(tools.C.GetBuilderHiringFee()),builder) end
     tools.C.RemoveAllOrders(builder)
     local idx=tools.C.CreateDeployToStationOrder(builder)
     if idx>0 then tools.env.SetOrderParam(tools.saved_lua(e[3]),idx,1,nil,tools.env.ConvertStringToLuaID(station_of(S,e[4])));tools.C.EnableOrder(builder,idx) end
     return 'order='..tostring(idx)
    end) end
  -- Cancelling the station's construction (the interact menu's buttonCancelConstruction): its first build task.
  elseif op=='cancel' then call=function(S)
    return S.with_scope('script.cancel',function()
     local station=tools.env.ConvertStringTo64Bit(station_of(S,e[3]))
     for _,progress in ipairs({true,false}) do
      local n=tonumber(tools.C.GetNumBuildTasks(station,0,progress,false))
      if n and n>0 then
       local tasks=tools.ffi.new('BuildTaskInfo[?]',n)
       n=tonumber(tools.C.GetBuildTasks(tasks,n,station,0,progress,false))
       if n>0 then return 'cancel='..tostring(tools.C.CancelConstruction(station,tasks[0].id)) end
      end
     end
     return 'no_task'
    end) end
  -- A shipyard's or wharf's queue row of this player's ships of one macro, cancelled by the interact menu's own buttons
  -- (the map's right click on the row): {t,'yard_cancel',station,macro,'one'|'all'[,building]}. 'one' is "Cancel
  -- construction" (buttonCancelConstruction: the row's first task), 'all' the grouped row's "Cancel all"
  -- (buttonCancelAllConstruction: every task of the row X4 lets go). The row as the map builds it: the player's tasks of
  -- that macro, the queued ones, else the ones in progress (or only those: 'building'). No scope: a plain click.
  elseif op=='yard_cancel' then call=function()
    for _,line in ipairs({'uint32_t GetNumBuildTasks(UniverseID,UniverseID,bool,bool);','uint32_t GetBuildTasks(BuildTaskInfo*,uint32_t,UniverseID,UniverseID,bool,bool);',
      'bool CanCancelConstruction(UniverseID containerid, BuildTaskID id);'}) do pcall(tools.ffi.cdef,line) end
    local station=tools.saved_id(e[3])
    local ids,where={},'-'
    for _,progress in ipairs(e[6]=='building' and {true} or {false,true}) do
     local n=tonumber(tools.C.GetNumBuildTasks(station,0,progress,false))
     if n and n>0 then
      local tasks=tools.ffi.new('BuildTaskInfo[?]',n)
      n=tonumber(tools.C.GetBuildTasks(tasks,n,station,0,progress,false))
      for i=0,n-1 do
       if tools.ffi.string(tasks[i].factionid)=='player' and tools.ffi.string(tasks[i].macro)==e[4] then ids[#ids+1]=tasks[i].id end
      end
     end
     if #ids>0 then where=progress and 'building' or 'queued';break end
    end
    if #ids==0 then return 'no_task' end
    local can=0
    for _,id in ipairs(ids) do if tools.C.CanCancelConstruction(station,id) then can=can+1 end end
    local menu
    for _,m in ipairs(type(tools.env.Menus)=='table' and tools.env.Menus or {}) do
     if type(m)=='table' and m.name=='InteractMenu' then menu=m end
    end
    if not menu then return 'no_menu' end
    local saved={menu.componentSlot,menu.construction,menu.shown}
    menu.componentSlot={component=station};menu.construction={id=ids[1],ids=ids,factionid='player',macro=e[4]};menu.shown=nil
    local ok,err=pcall(e[5]=='all' and menu.buttonCancelAllConstruction or menu.buttonCancelConstruction)
    menu.componentSlot,menu.construction,menu.shown=saved[1],saved[2],saved[3]
    return string.format('row=%d %s can=%d button=%s%s',#ids,where,can,e[5]=='all' and 'all' or 'one',ok and '' or ' err='..tostring(err):sub(1,80))
   end
  else error('unknown ui build script op '..tostring(op)) end
  by[at]=by[at] or {};by[at][#by[at]+1]={op=op,call=call}
 end
 return by
end
