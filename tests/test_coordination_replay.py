"""Coordination points, the real two-slot replay codec and menu callbacks."""
import unittest

from test_formation_replay import fleet, values


def setup(slot=1, **options):
    lua, g = fleet(slot, **options)
    lua.execute(r"""
        ffi.cdef[[
          typedef struct { uint32_t id; uint64_t owningcontrollable; size_t owningorderidx; bool reached; } SyncPointInfo2;
          typedef struct { const char *orderdef; bool enabled, isinfinite; } Order3;
        ]]
        local function unexpected() error('unsynchronized X4 menu mutation') end
        membership={};flags={};reached={};total={};record={};serial=123
        order='MoveWait'
        C.GetOrderID=function() return serial end
        C.GetNumOrders=function() return 1 end
        C.GetOrders3=function(b,n,h)
          assert(n==1);b[0].orderdef=order;b[0].enabled=not DISABLED;b[0].isinfinite=not FINITE
          return 1
        end
        C.GetSyncPointInfo2=function(h,i,s)
          assert(i==1)
          s.id=membership[tonumber(h)] or 0
          s.owningcontrollable=MANAGED and 20 or 0
          return MANAGED or s.id~=0
        end
        C.SetOrderSyncPointID=function(h,i,id,check)
          assert(id>0 and id<=10 and i==1)
          if REJECT then return false end
          if not check then
           membership[tonumber(h)]=id;total[id]=(total[id] or 0)+1
           record[#record+1]='set:'..tonumber(h)..':'..id
          end
          return true
        end
        C.RemoveOrderSyncPointID=function(h,i)
          local id=membership[tonumber(h)]
          assert(i==1 and id)
          membership[tonumber(h)]=nil;total[id]=total[id]-1
          record[#record+1]='remove:'..tonumber(h)
        end
        C.GetNumObjectsWithSyncPoint=function(id,ready)
          return (ready and reached or total)[id] or 0
        end
        C.GetSyncPointAutoRelease=function(id,all) return all and flags[id] or false end
        C.SetSyncPointAutoRelease=function(id,checked,any)
          assert(any==false);flags[id]=checked
          record[#record+1]='auto:'..id..':'..tostring(checked)
        end
        C.ReleaseOrderSyncPoint=function(id)
          -- Counts can remain available while X4 releases orders.
          record[#record+1]='release:'..id
        end
        map.shown,map.infoMode,map.infoTableMode=true,{left='orderqueue'},'info'
        map.infoSubmenuObject=100ULL
        map.infoTableData={left={},right={}}
        map.isInfoModeValidFor=function(_,mode) return mode=='orderqueue' end
        map.dropdownNewSyncPoint=unexpected
        map.buttonRemoveOrderSyncPoint=unexpected
        map.buttonReleaseSyncPoint=unexpected
        context.buttonTriggerSyncPoint=unexpected
        map.createOrderQueue=function(frame,mode,side)
          local info=ffi.new('SyncPointInfo2')
          local active=C.GetSyncPointInfo2(map.infoSubmenuObject,1,info)
          map.infoTableData[side].orders={{orderdef=order,isinfinite=not FINITE,hasSyncPoint=active,syncPointInfo=info}}
          local function row(tag)
           local r={rowdata=tag};for i=1,12 do r[i]={handlers={}} end
           r[12].handlers.onClick=unexpected
           return r
          end
          summary=row({'syncrelease',3})
          item=row({1,nil,'syncpointreleasesetting'})
          dropdown=row({1,nil,'syncoption'})
          dropdown[5].handlers.onDropDownConfirmed=unexpected
          frame.content={{rows={summary,item,dropdown}}}
          return 'panel'
        end
        function refresh() assert(map.createOrderQueue({},'orderqueue','left')=='panel') end
        function stage(slot,i,at)
          local op,hex=pushed[i][1],pushed[i][2]
          local payload=string.format('01%02x%02x01%02x%02x',at%256,math.floor(at/256)%256,op,#hex/2)..hex
          local inputs={'',''};inputs[slot]=payload
          S.section().apply(at+1,inputs)
        end
        if S.sync_points then S.sync_points.wrap();refresh() end
    """)
    return lua, g


class CoordinationTests(unittest.TestCase):
    def test_delivery_checks_company_ship_order_and_pending_queue_edits(self):
        for change in ("DEAD=1", "owner['100']='argon'", "INACTIVE=100", "OCCUPIED='100'",
                       "order='Wait'", "order='Trade'", "FINITE=true", "DISABLED=true",
                       "MANAGED=true", "membership[100]=2", "REJECT=true",
                       "K.queue_note(S,'100',25,{slot=2,first=1,last=1})"):
            with self.subTest(change=change):
                lua, g = setup()
                lua.execute("map.dropdownNewSyncPoint(1,'3');stage(1,1,21);" + change + ";apply(30,packet(1,1))")
                self.assertEqual(len(g.record), 0, values(g.logs))
                self.assertTrue(any("result=refused what=sync:" in r and 'unavailable' not in r
                                    for r in values(g.logs)), values(g.logs))

    def test_click_belongs_to_displayed_ship_order_and_correct_side(self):
        lua, g = setup()
        lua.execute("""
          serial=124;map.dropdownNewSyncPoint(1,'3')
          serial=123;map.infoSubmenuObject=200ULL;map.dropdownNewSyncPoint(1,'3')
          map.createOrderQueue({},'orderqueue','right')
          dropdown[5].handlers.onDropDownConfirmed(nil,'11')
          dropdown[5].handlers.onDropDownConfirmed(nil,'3')
          apply(30,packet(1,1))
        """)
        self.assertEqual(len(g.pushed), 1, values(g.logs))
        self.assertEqual(values(g.record), ["set:200:3"])

    def test_reject_stale_release_then_permit_a_new_click(self):
        lua, g = setup()
        lua.execute("""
          total[3],reached[3]=2,1
          map.buttonReleaseSyncPoint({id=3});stage(1,1,11)
          reached[3]=2;apply(20,packet(1,1))
          map.buttonReleaseSyncPoint({id=3});stage(1,2,22)
          apply(31,packet(1,2))
        """)
        self.assertEqual(values(g.record), ["release:3"], values(g.logs))
        self.assertIn("UI_REPLAY_APPLIED tick=20 slot=1 op=71 result=refused what=sync:changed", values(g.logs))
        self.assertIn("UI_REPLAY_APPLIED tick=31 slot=1 op=71 result=applied what=sync:release:3", values(g.logs))

    def test_no_managed_or_non_coop_point(self):
        for opts in (dict(SINGLE=True), dict(SEPARATE=True), dict(MASK=4)):
            _, g = setup(**opts)
            self.assertIsNone(g.S.sync_points)
            self.assertIsNone(g.S.unblocked['MapMenu.buttonRemoveOrderSyncPoint'])
        lua, g = setup()
        lua.execute("""
          MANAGED=true;refresh()
          map.dropdownNewSyncPoint(1,'3');map.buttonReleaseSyncPoint({id=0,owningcontrollable=20})
          map.buttonRemoveOrderSyncPoint(1,'left')
          context.syncpoint=3;context.syncpointorder=true;context.buttonTriggerSyncPoint()
        """)
        self.assertEqual(len(g.pushed), 0, values(g.logs))
        self.assertEqual(len(g.record), 0, values(g.logs))

    def test_map_writes_only_at_delivery_and_handles_remove(self):
        for kind in ("MoveWait", "Wait", "DockAndWait"):
            with self.subTest(order=kind):
                lua, g = setup()
                lua.execute("order='{}';refresh();map.dropdownNewSyncPoint(1,'3')".format(kind))
                self.assertEqual(len(g.pushed), 1, values(g.logs))
                self.assertEqual(len(g.record), 0)
                lua.execute("stage(1,1,21);apply(30,packet(1,1));refresh();map.buttonRemoveOrderSyncPoint(1,'left')")
                self.assertEqual(values(g.record), ["set:100:3"], values(g.logs))
                lua.execute("stage(1,2,33);apply(42,packet(1,2))")
                self.assertEqual(values(g.record), ["set:100:3", "remove:100"])
                self.assertTrue(any("what=sync:set:100:1:0" in s for s in values(g.logs)))

    def test_same_point_for_two_different_ships_is_allowed(self):
        lua, g = setup()
        lua.execute("""
          map.dropdownNewSyncPoint(1,'3')
          map.infoSubmenuObject=200ULL;refresh()
          map.dropdownNewSyncPoint(1,'3')
          stage(1,1,61);stage(2,2,61)
          apply(70,packet(1,1)..','..packet(2,2))
        """)
        self.assertEqual(values(g.record), ["set:100:3", "set:200:3"], values(g.logs))

    def test_both_auto_release_handlers_and_update_at_arrival(self):
        lua, g = setup()
        lua.execute("""
          total[3]=2;membership[100]=3;refresh()
          item[12].handlers.onClick(nil,true)
          apply(22,packet(1,1));refresh()
          summary[12].handlers.onClick(nil,false)
          apply(23,packet(1,2))
          reached[3]=2;S.sync_points.arrivals()
        """)
        self.assertEqual(values(g.record), ["auto:3:true", "auto:3:false"], values(g.logs))
        self.assertTrue(g.map.x4lan_draw)

    def test_only_one_release_even_before_reached_counts_change(self):
        for who in (1, 2):
            lua, g = setup(who)
            lua.execute("""
              total[3],reached[3]=2,2
              map.buttonReleaseSyncPoint({id=3})
              context.syncpoint=3;context.buttonTriggerSyncPoint()
              stage(1,1,101);stage(2,2,105)
              apply(110,packet(1,1));apply(114,packet(2,2))
            """)
            self.assertEqual(values(g.record), ["release:3"], values(g.logs))
            self.assertTrue(any("slot=2 op=71 result=refused what=sync:changed" in r for r in values(g.logs)))
            self.assertEqual(values(g.messages), ["order_refused:The coordination point or its orders have already changed."] if who==2 else [])
