#if TEST_TOOLS
// Only in builds with test tools (./build.sh); shipped builds (--dmg) leave it out.
import Foundation

/// Sample designs for the seeded Website project: an architecture diagram and an entity relation diagram.
enum SeedDesigns {
    static func architecture() -> DesignScene {
        func box(_ kind: DesignElement.Kind, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ text: String, _ background: String) -> DesignElement {
            var element = DesignElement(kind: kind, x: x, y: y, width: w, height: h)
            element.text = text
            element.backgroundColor = background
            element.fontSize = 18
            return element
        }
        func arrow(_ from: DesignElement, _ to: DesignElement, _ label: String = "", style: ArrowStyle = .straight) -> DesignElement {
            var element = DesignElement(kind: .arrow, x: 0, y: 0)
            element.setWorldPoints([from.center, to.center])
            element.startBinding = from.id
            element.endBinding = to.id
            element.text = label
            element.fontSize = 14
            element.arrowStyle = style
            return element
        }
        var title = DesignElement(kind: .text, x: 40, y: 10)
        title.text = "Website architecture"
        title.fontSize = 28
        title.fontFamily = .hand
        title.textAlign = .left
        DesignEditor.fitText(&title)
        let browser = box(.rectangle, 40, 140, 170, 80, "Browser", "blue")
        let cdn = box(.diamond, 290, 125, 150, 110, "CDN", "purple")
        let api = box(.rectangle, 540, 140, 170, 80, "API", "green")
        let database = box(.cylinder, 800, 120, 120, 130, "Postgres", "yellow")
        let worker = box(.rectangle, 540, 340, 170, 80, "Image worker", "orange")
        var storage = box(.ellipse, 800, 340, 140, 90, "Object storage", "gray")
        storage.roughness = 1
        var boundary = box(.rectangle, 510, 90, 450, 370, "", "transparent")
        boundary.strokeStyle = .dashed
        boundary.strokeColor = "gray"
        var cloud = DesignElement(kind: .text, x: 524, y: 98)
        cloud.text = "Cloud"
        cloud.fontSize = 16
        cloud.strokeColor = "gray"
        cloud.textAlign = .left
        DesignEditor.fitText(&cloud)
        let elements = [title, boundary, cloud, browser, cdn, api, database, worker, storage,
                        arrow(browser, cdn, "HTTPS"), arrow(cdn, api), arrow(api, database, "SQL"),
                        arrow(api, worker, "jobs", style: .elbow), arrow(worker, storage, style: .curved)]
        var scene = DesignScene(elements: elements)
        scene.updateBindings()
        return scene
    }

    static func schema() -> DesignScene {
        func entity(_ x: Double, _ name: String, _ fields: String) -> [DesignElement] {
            let group = UUID().uuidString
            var header = DesignElement(kind: .rectangle, x: x, y: 60, width: 220, height: 44)
            header.text = name
            header.backgroundColor = "blue"
            header.rounded = false
            header.fontSize = 18
            var body = DesignElement(kind: .rectangle, x: x, y: 104, width: 220, height: 120)
            body.text = fields
            body.rounded = false
            body.textAlign = .left
            body.fontFamily = .mono
            body.fontSize = 15
            header.groupIds = [group]
            body.groupIds = [group]
            return [header, body]
        }
        let users = entity(40, "users", "id         uuid PK\nemail      text\ncreated_at date")
        let orders = entity(420, "orders", "id         uuid PK\nuser_id    uuid FK\ntotal      money")
        var relation = DesignElement(kind: .arrow, x: 0, y: 0)
        relation.setWorldPoints([users[1].center, orders[1].center])
        relation.startBinding = users[1].id
        relation.endBinding = orders[1].id
        relation.startArrowhead = .one
        relation.endArrowhead = .zeroOrMany
        relation.text = "places"
        relation.fontSize = 14
        var scene = DesignScene(elements: users + orders + [relation])
        scene.updateBindings()
        return scene
    }
}
#endif
