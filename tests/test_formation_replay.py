"""An X4 order-list stub around the real menu wrappers, event codec and replay session."""
import unittest

from test_native_gate_ui_replay import client, values


def fleet(slot=1, **options):
    lua, g = client(SLOT=slot, **options)
    lua.execute(r'''
        ffi.cdef[[
          typedef struct { const char *orderdef; } Order;
          typedef struct { const char *shape; const char *name; uint32_t requiredSkill; float radius;
              bool rollMembers; bool rollFormation; size_t maxShipsPerLine; } UIFormationInfo;
        ]]
        K=X4LAN_UI_REPLAY_CORE
        KNOWN['400']='12345678'
        KNOWN['500']='11224488'
        owner={};captain='400';current='circle';skill=53;other='100';waits={};writes={};messages={}
        map={name='MapMenu',noupdate=true,infoSubmenuObject=make_id('100'),
          dropdownBehaviourFormation=function() error('unsynchronised dropdown') end}
        context={name='InteractMenu',componentSlot={component=100ULL},onCloseElement=function(why) closed=why end,
          buttonFormationShape=function() error('unsynchronised context') end}
        gate.ui_replay_local=function() return 1 end
        gate.ui_replay_ship_refused=function(id,slot) return OCCUPIED==id and 1 or 0 end
        gate.pilot_slot_dead=function(slot) return DEAD==slot and 1 or 0 end
        env.GetComponentData=function(handle,key)
          local id=ids[handle] or tostring(tonumber(handle))
          if key=='owner' then return owner[id] or 'player' end
          if key=='assignedpilot' then return make_id(captain),current end
        end
        env.GetCommander=function(handle) return make_id(other) end
        env.GetSubordinates=function(handle) return {make_id('300'),make_id('200')} end
        C.IsComponentClass=function(h,cls) return cls=='ship' end
        C.IsComponentOperational=function(h) return tonumber(h)~=INACTIVE end
        C.GetEntityCombinedSkill=function(...) return skill end
        C.GetNumFormationShapes=function() return 3 end
        C.GetFormationShapes=function(b,n)
          b[0].shape='lineabreast'
          b[1].shape='lineastern'
          b[2].shape='elite';b[2].requiredSkill=5
          return 3
        end
        C.GetNumOrders=function(h) return tonumber(h)==200 and 4 or 0 end
        C.GetOrders=function(b,n,h)
          b[0].orderdef='Escort';b[1].orderdef='MoveWait';b[2].orderdef='SupplyFleet';b[3].orderdef='Escort'
          return SHORT and 3 or 4
        end
        C.GetDefaultOrder=function(b,h) b.orderdef=tonumber(h)==200 and 'Escort' or 'SupplyFleet';return true end
        env.GetOrderParams=function(h,i)
          if i=='default' then return {{name='target'}} end
          return {{name='target',value=make_id(i==4 and '500' or '100')}}
        end
        C.SetFormationShape=function(h,shape)
          writes[#writes+1]=tonumber(h)..':'..shape
          current=shape
          local r=ffi.new('UIFormationInfo')
          r.shape=shape;r.radius=350;r.rollMembers=true;r.rollFormation=false;r.maxShipsPerLine=8
          return r
        end
        env.SetOrderParam=function(h,i,j,list,value)
          assert(not list)
          writes[#writes+1]=(tonumber(h) or ids[h])..':'..i..':'..j..':'..tostring(value)
          if BROKEN then error('engine rejected the write') end
        end
        env.AddUITriggeredEvent=function() error('private formation reached the engine') end
        S=K.session{gate=gate,C=C,env=env,mask=MASK or 388,log=log,own_slot=SLOT,
            slot_ships=function() return {} end,coop=not SEPARATE,mpp=not SINGLE,
            menus=function() return {map,context} end,
            say=function(kind,msg) messages[#messages+1]=kind..':'..msg end}
        S.menus.wait=function(spec) waits[#waits+1]=spec.redraw;last_wait=spec end
        function apply(tick,raw)
          DUE={[tick]=raw}
          S.apply(tick)
        end
        function packet(slot,i) return slot..':'..pushed[i][1]..':'..pushed[i][2] end
    ''')
    return lua, g


class FormationTests(unittest.TestCase):
    def test_map_and_context_send_one_choice_for_escort_and_supplier(self):
        for slot in (1, 2):
            with self.subTest(slot=slot):
                lua, g = fleet(slot)
                if slot == 1:
                    lua.execute("map.dropdownBehaviourFormation(nil,'lineabreast')")
                    self.assertFalse(g.map.noupdate)
                else:
                    lua.execute("context.buttonFormationShape('lineabreast',{})")
                    self.assertEqual(g.closed, "close")
                self.assertEqual(len(g.pushed), 1)
                self.assertEqual(len(g.writes), 0)
                lua.execute("apply(41,packet(SLOT,1))")
                self.assertEqual(values(g.results), ["41:1"], values(g.logs))
                self.assertIn(f"UI_REPLAY_APPLIED tick=41 slot={slot} op=71 result=applied what=formation:100:lineabreast", values(g.logs))
                self.assertEqual(len(g.pushed), 1)
                wanted = ["100:lineabreast"]
                for ship, index, start in ((200, 1, 2), (200, 3, 3), (200, "default", 2), (300, "default", 3)):
                    for k, value in enumerate(("lineabreast", 350, "true", "false", 8), start):
                        wanted.append(f"{ship}:{index}:{k}:{value}")
                self.assertEqual(values(g.writes), wanted)
                self.assertEqual(values(g.waits), ["MapMenu"])

    def test_menu_waits_for_the_leader_when_the_escort_has_already_changed(self):
        lua, g = fleet()
        lua.execute("""
          map.dropdownBehaviourFormation(nil,'lineabreast')
          apply(41,packet(1,1))
          current='circle'
        """)
        self.assertFalse(g.last_wait.after())
        g.current = "lineabreast"
        self.assertTrue(g.last_wait.after())
        self.assertEqual(len(g.pushed), 1)

    def test_incoming_target_edit_refreshes_the_selected_ship_after_application(self):
        lua, g = fleet(2)
        lua.execute("""
          map.shown,map.noupdate=true,false
          map.onUpdate=function() if map.refreshIF then refreshed=true end end
          env.getElapsedTime=function() return 2 end
          S.menus.on=true
          gate.ui_replay_queue_seen=function() return 0 end
          gate.ui_replay_queue_index=function(slot,ctl,idx) return idx end
          env.SetOrderParam(map.infoSubmenuObject,1,1,nil,7)
          apply(41,packet(1,1))
          S.menus.frame(41)
          map.onUpdate()
        """)
        self.assertIn("100:1:1:7", values(g.writes), values(g.logs))
        self.assertFalse(g.refreshed)
        lua.execute("S.menus.frame(42);map.onUpdate()")
        self.assertTrue(g.refreshed, values(g.logs))

    def test_conflicting_changes_from_two_menus_and_refresh_on_both_clients(self):
        for later in (0, 7):
            a, ga = fleet(1)
            b, gb = fleet(2)
            a.execute("map.dropdownBehaviourFormation(nil,'lineabreast')")
            b.execute("context.buttonFormationShape('lineastern')")
            first, second = b.eval('packet(2,1)'), a.eval('packet(1,1)')
            for lua, g in ((a, ga), (b, gb)):
                if later:
                    g.apply(52, first)
                    g.apply(52+later, second)
                else:
                    g.apply(52, first+";"+second)
                self.assertEqual(values(g.results), ["52:1", f"{52+later}:0"])
                self.assertEqual(g.current, "lineastern")
                self.assertEqual(len(g.writes), 21)
                self.assertEqual(values(g.waits), ["MapMenu", "MapMenu"])
                self.assertTrue(any("what=formation:changed" in r for r in values(g.logs)))
            self.assertEqual(values(ga.writes), values(gb.writes))
            self.assertEqual(len(ga.messages), 1)
            self.assertFalse(len(gb.messages))

    def test_changed_fleet_or_unavailable_captain_never_writes(self):
        for change in ("captain='500'", "owner['100']='teladi'", "owner['300']='argon'", "OCCUPIED='200'",
                       "OCCUPIED='100'", "DEAD=2", "INACTIVE=200", "SHORT=true", "other='500'",
                       "KNOWN['400']=nil", "KNOWN['100']=nil"):
            with self.subTest(change=change):
                lua, g = fleet(2)
                lua.execute("map.dropdownBehaviourFormation(nil,'lineabreast');"+change+";apply(89,packet(2,1))")
                self.assertEqual(values(g.results), ["89:0"])
                self.assertEqual(len(g.writes), 0)
                self.assertIsNone(g.FAILED)
        for choice in ("elite", "invented"):
            lua, g = fleet()
            g.map.dropdownBehaviourFormation(None, choice)
            lua.execute("apply(92,packet(1,1))")
            self.assertEqual(len(g.writes), 0)
            self.assertTrue(any("what=formation:skill" in r for r in values(g.logs)))

    def test_no_local_write_and_no_permission_for_unrelated_modes_or_raw_ids(self):
        for kw in (dict(SEPARATE=True), dict(SINGLE=True), dict(MASK=4+128), dict(MASK=256+128)):
            lua, g = fleet(**kw)
            self.assertIsNone(g.S.formation)
            self.assertFalse(g.S.unblocked["MapMenu.dropdownBehaviourFormation"])
            self.assertFalse(g.S.unblocked["InteractMenu.buttonFormationShape"])
        lua, g = fleet()
        lua.execute(r'''
            map.dropdownBehaviourFormation(nil,nil)
            map.dropdownBehaviourFormation(nil,'circle')
            KNOWN['400']=nil
            map.dropdownBehaviourFormation(nil,'lineabreast')
            local forged=K.encode_call({K.FORMATION_SCREEN,'shape',100,'circle','lineabreast',400},6,S.ctx,K.EVENT_FIT-1)
            apply(8,'1:71:01'..forged)
        ''')
        self.assertEqual((len(g.pushed), len(g.writes)), (0, 0))
        self.assertEqual(values(g.results), ["8:0"])
        self.assertEqual(g.S.refused, 1)

    def test_partial_engine_write_is_a_gate_failure(self):
        lua, g = fleet(BROKEN=True)
        lua.execute("map.dropdownBehaviourFormation(nil,'lineabreast');apply(20,packet(1,1))")
        self.assertEqual(g.FAILED, "ui_formation_write")
        self.assertEqual(values(g.results), ["20:0"])
