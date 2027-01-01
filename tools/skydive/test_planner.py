"""In-process checks. No listener, desktop session, cloud model or stored picture."""
import asyncio
import unittest

from planner import Frame, Hold, Session, android_rows, find, proof


class PlannerTest(unittest.IsolatedAsyncioTestCase):
    def task(self, goal, labels, observe=False):
        s = Session(None, dict(goal=goal, seconds=6, limit=4, observe_only=observe), {})
        f = Frame(b"", 600, 400, s.clock.now(), seq=1, meta={
            "rows": [dict(name=k, x=20, y=30) for k in labels], "id":"a"})
        s.ring.append(f)
        return s, f

    async def test_android_tree(self):
        item = dict(id=0, parent=-1, name="设置", role="Button", clickable=True, x=200, y=60)
        rows = android_rows([dict(item, command="ignored")], (600, 400))
        self.assertEqual(rows, [item])
        for invalid in (dict(item, x=600), dict(item, parent=0), dict(item, role="EditText"), dict(item, y=True)):
            with self.assertRaises(Hold):
                android_rows([invalid], (600, 400))
        s, f = self.task("点击 设置 然后 等待出现 通用", ["设置"])
        f.meta["android"] = rows
        self.assertEqual([x async for x in s.stream([], images=[f])], ["click 200 60\n"])
        f.meta["android"] = [item, dict(item, id=1)]
        with self.assertRaises(Hold):
            await s.choose(f, [f])
        f.meta["android"] = [dict(item, name="验证码")]
        with self.assertRaises(Hold):
            await s.choose(f, [f])

    async def test_android_inspect_and_ocr(self):
        s, f = self.task("inspect", ["text on canvas"])
        f.meta["android"] = [dict(id=0, name="Settings", x=100, y=80)]
        self.assertEqual(await s.choose(f, [f]), "done")
        self.assertEqual(s.labels, f.meta["android"])
        s, f = self.task("wait for Settings", ["Settings"], True)
        f.meta["android"] = [dict(name="Other", x=90, y=10)]
        self.assertEqual(await s.choose(f, [f]), "done")
        f.meta["rows"][0]["name"] = "Password"
        with self.assertRaises(Hold):
            await s.choose(f, [f])

    def test_identity(self):
        self.assertNotEqual(proof("k","client","x"), proof("k","server","x"))
        self.assertIsNone(find([{"name":"a"},{"name":"A"}],"a"))

    async def test_observe(self):
        s, f = self.task("等待出现 Settings", ["Settings"], True)
        self.assertEqual(await s.choose(f, [f]), "done")
        self.assertIs(s.verified, f)

    async def test_decisions(self):
        s, f = self.task("点击 Settings 然后 等待出现 Home", ["Settings"])
        self.assertEqual([x async for x in s.stream([], images=[f])], ["click 20 30\n"])
        s.history.append("click 20 30")
        f.meta["rows"] = [{"name":"Home","x":30,"y":40}]
        self.assertEqual(await s.choose(f, [f]), "done")
        s.verified = None
        s.ring.append(Frame(b"",600,400,s.clock.now(),seq=2))
        self.assertEqual([x async for x in s.stream([], images=[f])], ["wait 80\n"])

    async def test_handoff(self):
        for goal, rows in [("click Pay", ["Pay"]), ("inspect", ["Password"]), ("查看控件", ["验证码"])]:
            s, f = self.task(goal, rows)
            with self.assertRaises(Hold):
                await s.choose(f, [f])
        s, f = self.task("click Settings", ["Settings"], True)
        _ = [x async for x in s.stream([], images=[f])]
        self.assertEqual(s.reason, "blocked")
        s, f = self.task("unconfigured general request", ["Settings"])
        _ = [x async for x in s.stream([], images=[f])]
        self.assertEqual(s.reason, "needs_action")

    async def test_stop_wait(self):
        s, f = self.task("inspect",[])
        self.assertIsNone(await s.wait_change_after(f.t, .001))
        self.assertIs(await s.wait_first(), f)
        waiting = asyncio.create_task(s.wait_change_after(f.t, 10))
        waiting.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await waiting


if __name__ == "__main__":
    unittest.main()
