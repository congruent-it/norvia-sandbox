# Realistic applications, integrated only through AIS

The sandbox's purpose is to demo Norvia's business processes visually: someone clicks through a UI in one application and watches the result appear in another. So the TMS, WMS and ERP are built as realistic applications with real domain logic and a UI, not as simulators or static stubs. The applications never call each other directly. Every interaction between them goes through Azure Integration Services (Logic Apps, Service Bus, API Management), or, where there is no Azure, through the stand-ins and emulators that play those pieces (see Consequences), because the integration layer is what the demos are meant to show, and failures in it have to show up in the business process.

## Considered Options

- **Simulators** (thin apps with credible APIs and no domain UI): cheaper, but a demo can only show messages, not a business process a non-technical viewer can follow.
- **Static stubs** (WireMock-style): can't hold state, so they can't show the most important failure, "the order exists, but its status never updated".

## Consequences

Each application is a real build with its own domain model, persistence and UI. That cost is accepted. A point-to-point call between applications is a defect, even when it would be simpler.

Where the sandbox runs without Azure (under Aspire locally, or on Kubernetes, [ADR 0053](0053-kubernetes-runs-the-local-topology.md)), the rule holds for the integration layer's stand-ins: `LocalPartnerApi` plays API Management and the Logic Apps' HTTP triggers, the `Local*Worker` hosts play the Logic Apps, and the Service Bus emulators play Service Bus. The applications still never call each other directly, and failures still show up in the business process. The real Azure Integration Services are in play only in Azure. [local-vs-azure.md](../architecture/local-vs-azure.md) lists what plays what.
